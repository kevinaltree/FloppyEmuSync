# fat_defrag.py

A command-line tool for macOS that finds and fixes fragmented files on a
mounted **FAT12, FAT16 or FAT32** volume, such as a Floppy Emu SD card.

It complements the Floppy Emu Sync app. The app gets an unfragmented card by
erasing it and copying everything back. `fat_defrag.py` works **in place**: it
leaves the card's other files alone and rewrites only the files that are
fragmented. That makes it useful after you've copied an image to the card by
hand in Finder, or to check a card someone else prepared.

> [!WARNING]
> **Back up your SD card before running this script.**
>
> `--defrag` rewrites files on the card in place. A failing card, a
> yanked cable, a power loss or a bug can lose or damage files. Copy
> everything on the card to your Mac first, for example:
>
> ```sh
> rsync -a /Volumes/FLOPPY_EMU/ ~/FloppyEmuBackup/
> ```
>
> Keep the backup until you've tested the card in your Floppy Emu.
>
> **No warranty.** This software is provided "as is", with no warranty of any
> kind, express or implied, including any implied warranty of merchantability,
> fitness for a particular purpose or non-infringement. You use it at your own
> risk. The authors are not liable for any lost data, damaged cards or other
> harm that results from using it. See the [LICENSE](LICENSE) for the full terms.

## Requirements

- macOS (it uses `diskutil` and macOS `fcntl` calls)
- Python 3, standard library only; nothing to install
- `sudo`, because the script reads the card's raw device
- A FAT12/16/32 volume. exFAT and other file systems are refused.

## Quick start

```sh
# 1. Report only: lists fragmented files, changes nothing
sudo python3 fat_defrag.py /Volumes/FLOPPY_EMU

# 2. Report, then defragment (asks for confirmation first)
sudo python3 fat_defrag.py /Volumes/FLOPPY_EMU --defrag
```

**Back up the card before using `--defrag`**, and don't write to the card
from other programs while it runs.

## Options

```
sudo python3 fat_defrag.py MOUNT [--defrag] [--device DEV] [--include-system] [-y]
```

| Option | Meaning |
| --- | --- |
| `MOUNT` | Mount point of the FAT volume, e.g. `/Volumes/FLOPPY_EMU`. Must be an actual mount point. |
| `--defrag` | Defragment the fragmented files after the report. Without it, the script only reports. |
| `--device DEV` | Raw device to read, e.g. `/dev/rdisk4s1`. By default it is found with `diskutil info`. Use this only if detection picks the wrong device. |
| `--include-system` | Also report and defragment files inside macOS system folders (`.Spotlight-V100`, `.fseventsd`, `.Trashes`, `.TemporaryItems`). These are skipped by default. |
| `-y`, `--yes` | Don't ask for confirmation before defragmenting. |

## The report

Example:

```
Volume  : /Volumes/FLOPPY_EMU  (/dev/rdisk4s1)
Type    : FAT32, cluster size 32.0 KB, 242304 clusters
Files   : 41 scanned, 2 fragmented
Free    : 6.8 GB, largest contiguous free run 6.1 GB

 Frags        Size  Path
     3    40.0 MB  HD20/System 7.image
     2   800.0 KB  Floppies/Games.dsk

Run again with --defrag to defragment these files.
```

- **Frags** is the number of separate pieces a file is stored in. 1 means
  contiguous, so only files with 2 or more are listed.
- **Largest contiguous free run** is the biggest single block of free space.
  A file can only be made contiguous if it fits in a free run this large.
- If any **directories** are fragmented, they're listed as a note.
  The script doesn't move directories.

## Defragmenting

With `--defrag`, after you confirm, each fragmented file (most fragmented
first) is processed like this:

1. The file's SHA-256 hash is computed.
2. A temporary copy, `.~defrag-<name>`, is created in the same folder.
3. The macOS FAT driver gives out free clusters first-fit, so a new copy would
   normally just fill the same small gaps again. To prevent that, a temporary
   filler file, `.~defrag-filler` at the volume root, is grown until it fills
   every free gap ahead of the first free run big enough for the file.
4. The file is copied into the temporary file, and the filler is deleted.
5. The copy is checked against the original's hash.
6. The copy's cluster chain is read from the raw device. The copy **replaces
   the original only if it has fewer fragments.** Otherwise the copy is
   deleted and the original is kept.

Each file gets a one-line result:

| Result | Meaning |
| --- | --- |
| `3 -> 1 fragment(s)` | Replaced with a less fragmented copy. |
| `no improvement (copy had N fragments); kept original` | The copy wasn't better, so the original stays. |
| `skipped: not enough free space for a temporary copy` | The card needs at least the file's size free, plus two clusters. |
| `skipped: could not locate the copy on the raw device` | The copy couldn't be checked, so the original stays. |
| `FAILED: copy did not verify; original left untouched` | The copy's hash didn't match. |
| `FAILED: <error>` | An OS error, such as a full disk or a permission problem. |

A suffix of `(no contiguous free run large enough; copy may still fragment)`
means no free run was big enough for the file. The script still tries a copy
and keeps it only if it has fewer fragments.

At the end the volume is scanned again:

```
Done. Improved 2 file(s); 0 still fragmented.
```

## Safety

- **The FAT is never written directly.** Analysis reads the raw device
  read-only. Every change (creating, copying, renaming and deleting files)
  goes through the normal mounted file system and the macOS FAT driver, so the
  volume stays consistent.
- **The original is replaced only after the copy matches its hash** and is
  confirmed to be less fragmented. The swap is a single rename.
- **Free space drops for a while** as the filler file grows. The filler is
  removed after each file, even if something goes wrong.

## Things to know

- **You need free space.** Defragmenting a file needs room for a full second
  copy. To make it contiguous, the volume also needs a free run at least as big
  as the file. If the report shows a small largest free run, free up space or
  use the Floppy Emu Sync app, which erases and rewrites the card.
- **Only file contents and timestamps carry over.** The new copy keeps the
  original's modification and access times. Extended attributes and the
  creation date are not copied. Floppy Emu doesn't use either.
- **If the script is interrupted**, a `.~defrag-*` file may be left on the
  card. Your original file is intact unless the final rename already
  happened. You can delete leftover `.~defrag-*` files; the script also removes
  them the next time it processes that file.
- **Directories are not defragmented**, only reported.
- **Other programs writing to the card** while the script runs can take the
  free space it planned to use. The result is then checked as usual and kept
  only if it is better.

## Troubleshooting

| Message | Fix |
| --- | --- |
| `Permission denied reading /dev/rdiskN…` | Run with `sudo`. |
| `… is not a mount point.` | Pass the volume's mount point, e.g. `/Volumes/FLOPPY_EMU`, not a folder inside it. |
| `… is a 'xxx' volume, not FAT.` | The volume isn't FAT. Only FAT12/16/32 are supported. |
| `This is an exFAT volume…` | exFAT isn't supported. Floppy Emu needs FAT32 anyway. |
| `No FAT boot sector signature found…` | The device read is not a FAT volume. If you used `--device`, check that it names the partition (e.g. `rdisk4s1`), not the whole disk (`rdisk4`). |
