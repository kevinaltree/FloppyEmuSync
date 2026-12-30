#!/usr/bin/env python3
"""
fat_defrag.py - find and defragment fragmented files on a mounted FAT12/16/32
volume (e.g. an SD card) on macOS.

How it works
  * Analysis: reads the volume's boot sector, FAT and directory tree straight
    from the raw device (read-only) and follows every file's cluster chain.
    A file is fragmented if its clusters are not one contiguous run.
  * Defragmentation (--defrag): through the normal mounted filesystem, each
    fragmented file is copied to a temp file in the same folder, the copy is
    verified (SHA-256), and the copy's cluster chain is checked on the raw
    device. The original is replaced only if the copy has fewer fragments;
    otherwise the copy is removed. The FAT itself is never written by this
    script; all writes go through the macOS FAT driver, so the filesystem
    stays consistent.

  Copying can only produce a contiguous file if the volume has a contiguous
  run of free space big enough; the report shows the largest free run.

Usage
  sudo python3 fat_defrag.py /Volumes/CARD            # report only
  sudo python3 fat_defrag.py /Volumes/CARD --defrag   # report + defragment

Don't write to the card from other programs while this runs.
"""

import argparse
import hashlib
import os
import plistlib
import shutil
import struct
import subprocess
import sys
import time

SKIP_DIRS = {".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems"}
TEMP_PREFIX = ".~defrag-"
ALIGN = 4096  # raw-device reads must be block aligned


# --------------------------------------------------------------------------
# Raw device access
# --------------------------------------------------------------------------

class RawDevice:
    def __init__(self, path):
        self.fd = os.open(path, os.O_RDONLY)

    def read(self, offset, length):
        start = offset - (offset % ALIGN)
        end = offset + length
        end += (-end) % ALIGN
        out = bytearray()
        pos = start
        while pos < end:
            chunk = os.pread(self.fd, min(end - pos, 8 << 20), pos)
            if not chunk:
                break
            out += chunk
            pos += len(chunk)
        skip = offset - start
        return bytes(out[skip:skip + length])

    def close(self):
        os.close(self.fd)


# --------------------------------------------------------------------------
# FAT volume parsing
# --------------------------------------------------------------------------

class FatVolume:
    def __init__(self, dev):
        self.dev = dev
        bs = dev.read(0, 512)
        if bs[3:11] == b"EXFAT   ":
            sys.exit("This is an exFAT volume; only FAT12/16/32 is supported.")
        if bs[510:512] != b"\x55\xaa":
            sys.exit("No FAT boot sector signature found on the device.")

        (self.bytes_per_sec,) = struct.unpack_from("<H", bs, 11)
        self.sec_per_clus = bs[13]
        (self.reserved,) = struct.unpack_from("<H", bs, 14)
        self.num_fats = bs[16]
        (self.root_entries,) = struct.unpack_from("<H", bs, 17)
        (tot16,) = struct.unpack_from("<H", bs, 19)
        (fat16,) = struct.unpack_from("<H", bs, 22)
        (tot32,) = struct.unpack_from("<I", bs, 32)
        (fat32,) = struct.unpack_from("<I", bs, 36)
        (self.root_clus32,) = struct.unpack_from("<I", bs, 44)

        if self.bytes_per_sec not in (512, 1024, 2048, 4096) or not self.sec_per_clus:
            sys.exit("Boot sector does not look like a valid FAT BPB.")

        self.fat_secs = fat16 or fat32
        total_secs = tot16 or tot32
        root_secs = (self.root_entries * 32 + self.bytes_per_sec - 1) // self.bytes_per_sec
        self.first_data_sec = self.reserved + self.num_fats * self.fat_secs + root_secs
        self.root_dir_offset = (self.reserved + self.num_fats * self.fat_secs) * self.bytes_per_sec
        self.root_dir_size = root_secs * self.bytes_per_sec
        self.cluster_count = (total_secs - self.first_data_sec) // self.sec_per_clus
        self.cluster_size = self.sec_per_clus * self.bytes_per_sec

        if self.cluster_count < 4085:
            self.fat_type = 12
        elif self.cluster_count < 65525:
            self.fat_type = 16
        else:
            self.fat_type = 32
        self.eoc = {12: 0xFF8, 16: 0xFFF8, 32: 0x0FFFFFF8}[self.fat_type]
        self.bad = self.eoc - 1
        self.reload_fat()

    def reload_fat(self):
        raw = self.dev.read(self.reserved * self.bytes_per_sec,
                            self.fat_secs * self.bytes_per_sec)
        n = self.cluster_count + 2
        if self.fat_type == 32:
            self.fat = [v & 0x0FFFFFFF for v in struct.unpack_from("<%dI" % n, raw)]
        elif self.fat_type == 16:
            self.fat = list(struct.unpack_from("<%dH" % n, raw))
        else:
            fat = []
            for c in range(n):
                off = c * 3 // 2
                v = raw[off] | (raw[off + 1] << 8)
                fat.append(v >> 4 if c & 1 else v & 0xFFF)
            self.fat = fat

    def chain(self, first):
        """Return the list of clusters for a chain starting at `first`."""
        out = []
        c = first
        limit = self.cluster_count + 2
        while 2 <= c < limit and len(out) < limit:
            out.append(c)
            nxt = self.fat[c]
            if nxt >= self.bad or nxt < 2:
                break
            c = nxt
        return out

    def cluster_offset(self, c):
        return (self.first_data_sec + (c - 2) * self.sec_per_clus) * self.bytes_per_sec

    def read_chain(self, first):
        return b"".join(self.dev.read(self.cluster_offset(c), self.cluster_size)
                        for c in self.chain(first))

    def read_dir(self, first_cluster):
        """first_cluster 0 means the root directory."""
        if first_cluster == 0:
            if self.fat_type == 32:
                return self.read_chain(self.root_clus32)
            return self.dev.read(self.root_dir_offset, self.root_dir_size)
        return self.read_chain(first_cluster)

    def free_run_list(self):
        """List of (first_cluster, length) for every run of free clusters."""
        runs = []
        start = None
        fat = self.fat
        for c in range(2, self.cluster_count + 2):
            if fat[c] == 0:
                if start is None:
                    start = c
            elif start is not None:
                runs.append((start, c - start))
                start = None
        if start is not None:
            runs.append((start, self.cluster_count + 2 - start))
        return runs

    def free_runs(self):
        """Return (free_clusters, largest_contiguous_free_run) in clusters."""
        free = best = run = 0
        for c in range(2, self.cluster_count + 2):
            if self.fat[c] == 0:
                free += 1
                run += 1
                if run > best:
                    best = run
            else:
                run = 0
        return free, best


def fragments(clusters):
    if not clusters:
        return 0
    return 1 + sum(1 for a, b in zip(clusters, clusters[1:]) if b != a + 1)


def lfn_checksum(short11):
    s = 0
    for ch in short11:
        s = (((s & 1) << 7) + (s >> 1) + ch) & 0xFF
    return s


def parse_dir_entries(data):
    """Yield (name, attr, first_cluster, size) for live entries."""
    lfn_parts = {}
    lfn_sum = None
    for i in range(0, len(data) - 31, 32):
        e = data[i:i + 32]
        b0 = e[0]
        if b0 == 0x00:
            break
        if b0 == 0xE5:
            lfn_parts, lfn_sum = {}, None
            continue
        attr = e[11]
        if attr == 0x0F:
            seq = b0 & 0x1F
            if b0 & 0x40:
                lfn_parts = {}
                lfn_sum = e[13]
            chars = e[1:11] + e[14:26] + e[28:32]
            lfn_parts[seq] = chars.decode("utf-16-le", "replace")
            continue
        if attr & 0x08:  # volume label
            lfn_parts, lfn_sum = {}, None
            continue

        short = e[0:11]
        name = None
        if lfn_parts and lfn_sum == lfn_checksum(short):
            full = "".join(lfn_parts[k] for k in sorted(lfn_parts))
            name = full.split("\x00", 1)[0]
        if not name:
            base = bytearray(short[0:8])
            if base[0] == 0x05:
                base[0] = 0xE5
            base = bytes(base).decode("cp437").rstrip()
            ext = short[8:11].decode("cp437").rstrip()
            if e[12] & 0x08:
                base = base.lower()
            if e[12] & 0x10:
                ext = ext.lower()
            name = base + ("." + ext if ext else "")
        lfn_parts, lfn_sum = {}, None

        hi, = struct.unpack_from("<H", e, 20)
        lo, = struct.unpack_from("<H", e, 26)
        size, = struct.unpack_from("<I", e, 28)
        yield name, attr, (hi << 16) | lo, size


def scan(vol):
    """Walk the whole tree. Returns list of dicts for files and directories."""
    results = []
    stack = [("", 0)]
    seen = set()
    while stack:
        rel, dclus = stack.pop()
        if dclus in seen:
            continue
        seen.add(dclus)
        for name, attr, first, size in parse_dir_entries(vol.read_dir(dclus)):
            if name in (".", ".."):
                continue
            path = f"{rel}/{name}" if rel else name
            is_dir = bool(attr & 0x10)
            clusters = vol.chain(first) if first else []
            results.append({
                "path": path, "is_dir": is_dir, "first": first, "size": size,
                "clusters": len(clusters), "frags": fragments(clusters),
                "parent": dclus,
            })
            if is_dir and first:
                stack.append((path, first))
    return results


def find_entry(vol, parent_cluster, name):
    for n, attr, first, size in parse_dir_entries(vol.read_dir(parent_cluster)):
        if n == name:
            return first, size
    return None


# --------------------------------------------------------------------------
# Defragmentation (via the mounted filesystem)
# --------------------------------------------------------------------------

F_NOCACHE = 48
F_PREALLOCATE = 42
F_ALLOCATECONTIG = 0x2
F_ALLOCATEALL = 0x4
F_PEOFPOSMODE = 3


def try_preallocate(fd, size):
    """Ask the driver for contiguous space. Ignored if unsupported."""
    import fcntl
    try:
        fst = struct.pack("=Iiqqq", F_ALLOCATECONTIG | F_ALLOCATEALL,
                          F_PEOFPOSMODE, 0, size, 0)
        fcntl.fcntl(fd, F_PREALLOCATE, fst)
        return True
    except OSError:
        return False


def sha256_file(path):
    import fcntl
    h = hashlib.sha256()
    with open(path, "rb") as f:
        try:
            fcntl.fcntl(f.fileno(), F_NOCACHE, 1)
        except OSError:
            pass
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def fill_holes(vol, filler_path, needed):
    """
    The FAT driver allocates first-fit, so a copy would just fall back into
    the small free holes. Grow a filler file until every free cluster in
    front of the first free run big enough for `needed` clusters is used up.
    Returns True when the next allocation should land in that run.
    """
    zeros = bytes(1 << 20)
    with open(filler_path, "ab") as f:
        for _ in range(10):
            vol.reload_fat()
            runs = vol.free_run_list()
            target = next((r for r in runs if r[1] >= needed), None)
            if target is None:
                return False
            before = sum(n for start, n in runs if start < target[0])
            if before == 0:
                return True
            remaining = before * vol.cluster_size
            while remaining:
                n = min(remaining, len(zeros))
                f.write(zeros[:n])
                remaining -= n
            f.flush()
            os.fsync(f.fileno())
            os.sync()
    return False


def defrag_file(vol, mount, item):
    src = os.path.join(mount, item["path"])
    dirname, base = os.path.split(src)
    tmp_name = TEMP_PREFIX + base
    tmp = os.path.join(dirname, tmp_name)
    filler = os.path.join(mount, TEMP_PREFIX + "filler")
    st = os.stat(src)

    vol.reload_fat()
    free, largest = vol.free_runs()
    needed = item["clusters"]
    if free < needed + 2:
        return "skipped: not enough free space for a temporary copy"
    note = "" if largest >= needed else \
        " (no contiguous free run large enough; copy may still fragment)"

    replaced = False
    try:
        for p in (tmp, filler):
            if os.path.exists(p):
                os.remove(p)
        src_hash = sha256_file(src)

        # Create the directory entries first, so any directory growth happens
        # before the free space is measured.
        open(tmp, "wb").close()
        open(filler, "wb").close()
        os.sync()
        if not note:
            fill_holes(vol, filler, needed)

        with open(src, "rb") as fin, open(tmp, "r+b") as fout:
            try_preallocate(fout.fileno(), st.st_size)
            shutil.copyfileobj(fin, fout, 1 << 20)
            fout.flush()
            fout.truncate(st.st_size)
            os.fsync(fout.fileno())
        os.utime(tmp, ns=(st.st_atime_ns, st.st_mtime_ns))
        os.remove(filler)
        os.sync()

        if sha256_file(tmp) != src_hash:
            return "FAILED: copy did not verify; original left untouched"

        # Look at where the copy landed, on the raw device.
        new_frags = None
        for _ in range(5):
            vol.reload_fat()
            ent = find_entry(vol, item["parent"], tmp_name)
            if ent and ent[0] and ent[1] == st.st_size:
                new_frags = fragments(vol.chain(ent[0]))
                break
            time.sleep(0.5)
            os.sync()

        if new_frags is None:
            return "skipped: could not locate the copy on the raw device"
        if new_frags >= item["frags"]:
            return f"no improvement (copy had {new_frags} fragments); kept original{note}"

        os.replace(tmp, src)
        replaced = True
        os.sync()
        return f"{item['frags']} -> {new_frags} fragment(s){note}"
    finally:
        for p in ((filler,) if replaced else (filler, tmp)):
            try:
                os.remove(p)
            except FileNotFoundError:
                pass
        os.sync()
        vol.reload_fat()


# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------

def device_for_mount(mount):
    out = subprocess.run(["diskutil", "info", "-plist", mount],
                         capture_output=True, check=True).stdout
    info = plistlib.loads(out)
    fs = (info.get("FilesystemType") or "").lower()
    if fs and fs not in ("msdos", "fat"):
        sys.exit(f"{mount} is a '{fs}' volume, not FAT.")
    node = info["DeviceNode"]  # /dev/diskNsM
    return node.replace("/dev/disk", "/dev/rdisk", 1)


def human(n):
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return f"{n:.1f} {unit}" if unit != "B" else f"{n} B"
        n /= 1024


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("mount", help="mount point of the FAT volume, e.g. /Volumes/CARD")
    ap.add_argument("--defrag", action="store_true",
                    help="defragment the fragmented files (default: report only)")
    ap.add_argument("--device", help="raw device to read (default: found from the mount)")
    ap.add_argument("--include-system", action="store_true",
                    help="also handle macOS system folders such as .Spotlight-V100")
    ap.add_argument("-y", "--yes", action="store_true", help="don't ask for confirmation")
    args = ap.parse_args()

    mount = os.path.abspath(args.mount)
    if not os.path.ismount(mount):
        sys.exit(f"{mount} is not a mount point.")
    device = args.device or device_for_mount(mount)

    try:
        dev = RawDevice(device)
    except PermissionError:
        sys.exit(f"Permission denied reading {device}. Run with sudo.")

    vol = FatVolume(dev)
    print(f"Volume  : {mount}  ({device})")
    print(f"Type    : FAT{vol.fat_type}, cluster size {human(vol.cluster_size)}, "
          f"{vol.cluster_count} clusters")

    items = scan(vol)
    def skipped(it):
        return (not args.include_system and
                it["path"].split("/", 1)[0] in SKIP_DIRS)

    files = [i for i in items if not i["is_dir"] and not skipped(i)]
    dirs = [i for i in items if i["is_dir"] and not skipped(i)]
    frag_files = sorted((f for f in files if f["frags"] > 1),
                        key=lambda f: (-f["frags"], f["path"]))
    frag_dirs = [d for d in dirs if d["frags"] > 1]
    free, largest = vol.free_runs()

    print(f"Files   : {len(files)} scanned, {len(frag_files)} fragmented")
    print(f"Free    : {human(free * vol.cluster_size)}, largest contiguous free run "
          f"{human(largest * vol.cluster_size)}")
    print()

    if frag_files:
        print(f"{'Frags':>6}  {'Size':>10}  Path")
        for f in frag_files:
            print(f"{f['frags']:>6}  {human(f['size']):>10}  {f['path']}")
    else:
        print("No fragmented files found.")
    if frag_dirs:
        print(f"\nNote: {len(frag_dirs)} directory(ies) are fragmented "
              "(directories are not moved by this script):")
        for d in frag_dirs:
            print(f"  {d['frags']:>4}  {d['path']}/")

    if not args.defrag or not frag_files:
        if frag_files and not args.defrag:
            print("\nRun again with --defrag to defragment these files.")
        dev.close()
        return

    if not args.yes:
        ans = input(f"\nDefragment {len(frag_files)} file(s) on {mount}? "
                    "Back up the card first. [y/N] ")
        if ans.strip().lower() not in ("y", "yes"):
            print("Cancelled.")
            return

    print()
    improved = 0
    for f in frag_files:
        try:
            result = defrag_file(vol, mount, f)
        except OSError as e:
            result = f"FAILED: {e}"
        if "->" in result:
            improved += 1
        print(f"{f['path']}: {result}")

    vol.reload_fat()
    remaining = [i for i in scan(vol)
                 if not i["is_dir"] and not skipped(i) and i["frags"] > 1]
    print(f"\nDone. Improved {improved} file(s); {len(remaining)} still fragmented.")
    dev.close()


if __name__ == "__main__":
    main()
