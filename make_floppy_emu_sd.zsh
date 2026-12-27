#!/usr/bin/env zsh
# Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
#
# make_floppy_emu_sd.zsh
#
# Erase the SD card named FLOPPY_EMU as FAT32 (MBR), then copy the contents of
# your Disk Library folder (default: ./library) onto it so every file is
# stored contiguously (unfragmented), which Floppy Emu requires. Finally it
# reads the card's FAT directly to prove that no file is fragmented.
#
# How fragmentation is avoided:
#   * The card is freshly formatted, so all free space is one contiguous run.
#   * Spotlight, fseventsd and Trash are disabled on the card *before* copying,
#     so macOS doesn't write its own files in between ours.
#   * Every directory is created first, then files are copied one at a time, in
#     sorted order, with no parallel writers. The FAT driver hands out clusters
#     sequentially, so each file lands in one unbroken run.
#   * Extended attributes / resource forks are not copied (cp -X,
#     COPYFILE_DISABLE=1), and .DS_Store files are skipped.
#   * macOS still creates a small "._" AppleDouble file for every file and
#     folder written to FAT (it tags new files with com.apple.provenance), and
#     this can't be prevented. These don't split our files, and they're deleted
#     only after all copying is done, so the gaps they leave can't be reused
#     by a file that's still being written.
#   * If something still splits a file (macOS writes small housekeeping files
#     in the background, and on a slow card one can land mid-copy), --repair
#     recopies that file into the free space at the end, where it is whole.
#
# Usage:
#   ./make_floppy_emu_sd.zsh               # erase, copy, verify
#   ./make_floppy_emu_sd.zsh --no-verify   # skip the FAT check (no sudo needed)
#   ./make_floppy_emu_sd.zsh --verify-only # only check an existing card
#   ./make_floppy_emu_sd.zsh --library DIR # use a different Disk Library folder
#   ./make_floppy_emu_sd.zsh --yes         # don't pause before erasing
#   ./make_floppy_emu_sd.zsh --no-eject    # leave the card mounted at the end
#   ./make_floppy_emu_sd.zsh --keep-appledouble  # leave the "._" files for now
#   ./make_floppy_emu_sd.zsh --repair /path/on/card [--repair ...]
#                                          # recopy split files to fresh space
#   ./make_floppy_emu_sd.zsh --cleanup     # delete "._" and .DS_Store files
#
# The verify step reads the raw device, which needs sudo (you'll be prompted).

emulate -L zsh
setopt err_exit pipe_fail no_unset

VOLNAME="FLOPPY_EMU"           # FAT32 label: uppercase, max 11 chars
SCRIPT_DIR=${0:A:h}
LIBRARY="$SCRIPT_DIR/library"
MAX_CARD_BYTES=$(( 256 * 1000 * 1000 * 1000 ))   # refuse anything bigger: probably not an SD card
DO_VERIFY=1
VERIFY_ONLY=0
ASSUME_YES=0
DO_EJECT=1
KEEP_APPLEDOUBLE=0
CLEANUP_ONLY=0
typeset -a REPAIR=()

die()  { print -u2 -- "ERROR: $*"; exit 1 }
info() { print -- "==> $*" }
warn() { print -- "==> Warning: $*" }

# Wait until nothing else is writing to the card: its file list and used
# space must stay the same for 3 seconds in a row (gives up after 30 s).
settle_card() {
  # Note: this script runs with err_exit, so avoid (( x++ )) (it "fails" when
  # x is 0) and don't let a find or df hiccup end the script.
  local mnt=$1 last= now=
  integer quiet=0 tries=0
  info "Waiting for the card to settle..."
  sync
  while (( quiet < 3 && tries < 30 )); do
    sleep 1
    tries+=1
    now="$( { find "$mnt" -print 2>/dev/null || true; } | wc -l) $( { df -k "$mnt" 2>/dev/null || true; } | awk 'NR==2 {print $3}')"
    if [[ $now == "$last" ]]; then quiet+=1; else quiet=0; last=$now; fi
  done
  if (( quiet < 3 )); then warn "The card was still busy after 30 s; continuing anyway."; fi
}

while (( $# )); do
  case $1 in
    --no-verify)   DO_VERIFY=0 ;;
    --verify-only) VERIFY_ONLY=1 ;;
    --yes)         ASSUME_YES=1 ;;
    --no-eject)    DO_EJECT=0 ;;
    --keep-appledouble) KEEP_APPLEDOUBLE=1 ;;
    --cleanup)     CLEANUP_ONLY=1 ;;
    --repair)      shift; (( $# )) || die "--repair needs a path on the card"; REPAIR+=("${1#/}") ;;
    --library|--staging)   # --staging: old name, still accepted
                   shift; (( $# )) || die "--library needs a directory"; LIBRARY=${1:A} ;;
    -h|--help)     sed -n '2,41p' "$0"; exit 0 ;;
    *)             die "unknown option: $1" ;;
  esac
  shift
done

plist_get() {  # plist_get <key> <device-or-volume>
  diskutil info -plist "$2" 2>/dev/null | plutil -extract "$1" raw -o - - 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# FAT32 contiguity checker (reads the raw partition; run as root)
# ---------------------------------------------------------------------------
verify_card() {
  local part=$1                       # e.g. disk4s1
  local py; py=$(command -v python3) || die "python3 not found; rerun with --no-verify"
  info "Unmounting /dev/$part to check the FAT directly (sudo needed)..."
  diskutil unmount "/dev/$part" >/dev/null
  local rc=0
  sudo "$py" -I - "/dev/r$part" <<'PY' || rc=$?
import os, struct, sys

dev = sys.argv[1]
fd = os.open(dev, os.O_RDONLY)
SECT = 512

def read(off, length):
    # raw devices need sector-aligned reads
    start = off - (off % SECT)
    end = off + length
    end += (-end) % SECT
    buf = bytearray()
    while len(buf) < end - start:
        chunk = os.pread(fd, min(1 << 20, end - start - len(buf)), start + len(buf))
        if not chunk:
            raise IOError("short read")
        buf += chunk
    return bytes(buf[off - start: off - start + length])

bs = read(0, 512)
bps, spc, rsvd, nfats = struct.unpack_from("<HBHB", bs, 11)
fatsz = struct.unpack_from("<I", bs, 36)[0]
root = struct.unpack_from("<I", bs, 44)[0]
if bs[82:90] != b"FAT32   " or fatsz == 0:
    sys.exit("Not a FAT32 volume")
csize = bps * spc
fat_off = rsvd * bps
data_off = (rsvd + nfats * fatsz) * bps
fat = read(fat_off, fatsz * bps)
nent = len(fat) // 4
FAT = struct.unpack_from("<%dI" % nent, fat)
EOC = 0x0FFFFFF8

def chain(c):
    out = []
    seen = 0
    while 2 <= c < EOC:
        out.append(c)
        c = FAT[c] & 0x0FFFFFFF
        seen += 1
        if seen > nent:
            raise ValueError("FAT loop")
    return out

def read_dir(c):
    data = b"".join(read(data_off + (x - 2) * csize, csize) for x in chain(c))
    lfn = []
    for i in range(0, len(data), 32):
        e = data[i:i + 32]
        if e[0] == 0x00:
            break
        if e[0] == 0xE5:
            lfn = []
            continue
        attr = e[11]
        if attr == 0x0F:
            part = e[1:11] + e[14:26] + e[28:32]
            lfn.insert(0, part.decode("utf-16-le", "replace").split("\x00")[0].replace("\uffff", ""))
            continue
        if attr & 0x08:
            lfn = []
            continue
        if lfn:
            name = "".join(lfn)
        else:
            base = e[0:8].decode("latin-1").rstrip()
            ext = e[8:11].decode("latin-1").rstrip()
            if e[12] & 0x08: base = base.lower()   # NT lowercase flags
            if e[12] & 0x10: ext = ext.lower()
            name = base + ("." + ext if ext else "")
        lfn = []
        if name in (".", ".."):
            continue
        first = (struct.unpack_from("<H", e, 20)[0] << 16) | struct.unpack_from("<H", e, 26)[0]
        size = struct.unpack_from("<I", e, 28)[0]
        yield name, attr, first, size

bad, files, dirs = [], 0, 0
def walk(c, path):
    global files, dirs
    for name, attr, first, size in read_dir(c):
        p = path + "/" + name
        if name.startswith("."):   # hidden macOS housekeeping; Floppy Emu ignores it
            continue
        if attr & 0x10:
            dirs += 1
            walk(first, p)
            continue
        if size == 0:
            continue
        files += 1
        ch = chain(first)
        need = -(-size // csize)
        runs = 1 + sum(1 for a, b in zip(ch, ch[1:]) if b != a + 1)
        if runs > 1 or len(ch) != need:
            bad.append((p, runs, len(ch), need))

walk(root, "")
print(f"    checked {files} files in {dirs} folders (cluster size {csize // 1024} KB)")
if bad:
    print("    FRAGMENTED / BAD FILES:")
    for p, runs, have, need in bad:
        print(f"      {p}: {runs} fragments, {have}/{need} clusters")
    sys.exit(2)
print("    all files are contiguous")
PY
  diskutil mount "/dev/$part" >/dev/null || true
  return $rc
}

# ---------------------------------------------------------------------------
# Find and sanity-check the card
# ---------------------------------------------------------------------------
[[ -d /Volumes/$VOLNAME ]] || die "No volume named $VOLNAME is mounted. Insert the card and try again."

PART=$(plist_get DeviceIdentifier "/Volumes/$VOLNAME")
DISK=$(plist_get ParentWholeDisk "/Volumes/$VOLNAME")
[[ -n $PART && -n $DISK ]] || die "Could not identify the device for $VOLNAME"

INTERNAL=$(plist_get Internal "/dev/$DISK")
REMOVABLE=$(plist_get RemovableMediaOrExternalDevice "/dev/$DISK")
PROTOCOL=$(plist_get BusProtocol "/dev/$DISK")
SIZE=$(plist_get TotalSize "/dev/$DISK")
[[ $DISK == disk0 || $DISK == disk1 ]] && die "Refusing to touch $DISK (system disk)"
[[ $PROTOCOL == "Secure Digital" || $REMOVABLE == true || $INTERNAL == false ]] \
  || die "/dev/$DISK doesn't look like a removable SD card (protocol: $PROTOCOL); refusing"
(( SIZE > 0 && SIZE <= MAX_CARD_BYTES )) || die "/dev/$DISK is $SIZE bytes; too large to be the SD card, refusing"

if (( VERIFY_ONLY )); then
  verify_card "$PART"
  exit $?
fi

if (( ${#REPAIR} )) || (( CLEANUP_ONLY )); then
  MNT=$(plist_get MountPoint "/dev/$PART")
  [[ -n $MNT && -d $MNT ]] || die "$VOLNAME is not mounted"
  export COPYFILE_DISABLE=1
fi

# Repair: something on the Mac wrote to the card in the middle of a copy and
# split a file. Recopy each split file into the free space after everything
# else (one unbroken run on a freshly erased card), then swap it in. All the
# new copies are made before any original is deleted, so a new copy can't be
# put into the holes an old one leaves behind. Run this before --cleanup, for
# the same reason: deleting the "._" files leaves holes too.
if (( ${#REPAIR} )); then
  settle_card "$MNT"
  typeset -i i=0
  typeset -a tmps=()
  for rel in "${REPAIR[@]}"; do
    [[ -f "$MNT/$rel" ]] || die "Not on the card: /$rel"
    i+=1
    tmp="${rel:h}/.fes-repair-$i.tmp"; [[ $rel == */* ]] || tmp=".fes-repair-$i.tmp"
    info "Recopying /$rel"
    cp -X -p -- "$MNT/$rel" "$MNT/$tmp"
    tmps+=("$tmp")
  done
  sync
  for rel in "${REPAIR[@]}"; do rm -f -- "$MNT/$rel"; done
  i=0
  for rel in "${REPAIR[@]}"; do i+=1; mv -- "$MNT/${tmps[$i]}" "$MNT/$rel"; done
  sync
  info "Repair complete."
  exit 0
fi

if (( CLEANUP_ONLY )); then
  find "$MNT" -name '._*' -delete 2>/dev/null || true
  find "$MNT" -name .DS_Store -delete 2>/dev/null || true
  sync
  info "Cleanup complete."
  exit 0
fi

[[ -d $LIBRARY ]] || die "Disk Library folder not found: $LIBRARY"

# Total bytes to copy (rounded up to 32 KB clusters) vs card size
NEED=$(find "$LIBRARY" -type f ! -name .DS_Store ! -name '._*' -print0 \
        | xargs -0 stat -f %z | awk '{ t += int(($1 + 32767) / 32768) * 32768 } END { printf "%d", t }')
(( NEED < SIZE * 97 / 100 )) || die "Disk Library ($NEED bytes) won't fit on the card ($SIZE bytes)"

print
diskutil list "/dev/$DISK"
print
print "Source : $LIBRARY ($(( NEED / 1048576 )) MB)"
print "Target : /dev/$DISK ($(( SIZE / 1000000000 )) GB, $PROTOCOL), currently mounted as /Volumes/$VOLNAME"
print
(( ASSUME_YES )) || read -r "?Press Enter to erase /dev/$DISK and continue (Ctrl-C to cancel)... "

# ---------------------------------------------------------------------------
# Format
# ---------------------------------------------------------------------------
info "Formatting /dev/$DISK as FAT32 (MBR), label $VOLNAME..."
diskutil eraseDisk FAT32 "$VOLNAME" MBRFormat "/dev/$DISK"

PART="${DISK}s1"
MNT=$(plist_get MountPoint "/dev/$PART")
[[ -n $MNT && -d $MNT ]] || die "Card did not remount after formatting"
[[ $(plist_get FilesystemType "/dev/$PART") == msdos ]] || die "Formatted volume isn't FAT"

# Stop macOS from writing its housekeeping files during the copy
info "Disabling Spotlight / fseventsd / Trash on the card..."
touch "$MNT/.metadata_never_index"
mkdir -p "$MNT/.fseventsd" && touch "$MNT/.fseventsd/no_log"
rm -rf "$MNT/.Trashes" && touch "$MNT/.Trashes"
mdutil -i off "$MNT" >/dev/null 2>&1 || true
# Don't erase or delete the Spotlight store (mdutil -E, rm .Spotlight-V100):
# Spotlight would rebuild it in the background, mid-copy. Leave whatever
# exists alone (Floppy Emu ignores dot folders) and wait for the card to go
# quiet before copying anything. On a slow card a background write can still
# arrive mid-copy and split a file; the app then fixes it with --repair.
settle_card "$MNT"

# ---------------------------------------------------------------------------
# Copy: all folders first, then files one at a time in sorted order
# ---------------------------------------------------------------------------
export COPYFILE_DISABLE=1
cd "$LIBRARY"

info "Creating folders..."
find . -mindepth 1 -type d -print0 | sort -z | while IFS= read -r -d '' d; do
  mkdir -p "$MNT/${d#./}"
done

info "Copying files sequentially..."
typeset -i n=0 total
total=$(find . -type f ! -name .DS_Store ! -name '._*' ! -name $'Icon\r' | wc -l)
find . -type f ! -name .DS_Store ! -name '._*' ! -name $'Icon\r' -print0 | sort -z \
| while IFS= read -r -d '' f; do
  n+=1
  rel=${f#./}
  printf '  [%d/%d] %s\n' $n $total "$rel"
  cp -X -p -- "$rel" "$MNT/$rel"
done
sync

# Belt and braces: remove any AppleDouble / Finder files that slipped in.
# The app passes --keep-appledouble so it can repair split files first, then
# runs --cleanup (see --repair for why the order matters).
if (( ! KEEP_APPLEDOUBLE )); then
  find "$MNT" -name '._*' -delete 2>/dev/null || true
  find "$MNT" -name .DS_Store -delete 2>/dev/null || true
  sync
fi
cd "$SCRIPT_DIR"

info "Copy complete."

# ---------------------------------------------------------------------------
# Verify
# ---------------------------------------------------------------------------
if (( DO_VERIFY )); then
  if verify_card "$PART"; then
    info "SD card is ready for Floppy Emu."
  else
    die "Fragmentation check FAILED (see above)."
  fi
fi

if (( DO_EJECT )); then
  info "Ejecting /dev/$DISK..."
  diskutil eject "/dev/$DISK" >/dev/null && info "Done. You can remove the card."
else
  info "Done."
fi
