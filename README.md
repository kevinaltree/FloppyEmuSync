<p align="center">
  <img src="Icon/AppIcon.png" width="128" height="128" alt="Floppy Emu Sync icon">
</p>

<h1 align="center">Floppy Emu Sync</h1>

<p align="center">
  A macOS menu bar app (and shell script) that writes a <b>Floppy Emu</b> SD card from a folder on your Mac,<br>
  with every disk image stored unfragmented and checked afterwards to prove it.
</p>

---

> [!CAUTION]
> **Every sync erases the SD card.** Before copying, Floppy Emu Sync completely
> erases the card named `FLOPPY_EMU` and then writes it again from your Disk
> Library. **Anything on the card that isn't in your Disk Library is lost.**
> Back up the card first if it holds anything you want to keep.
>
> **No warranty.** This software is provided "as is", with no warranty of any
> kind, express or implied, including any implied warranty of merchantability,
> fitness for a particular purpose or non-infringement. You use it at your own
> risk. The authors are not liable for any lost data, damaged cards or other
> harm that results from using it. See the [LICENSE](LICENSE) for the full terms.

## Why this exists

[Floppy Emu](https://www.bigmessowires.com/floppy-emu/) by Big Mess o' Wires is a floppy and hard disk emulator for vintage Apple computers (compact Macs, the Mac II family, the Apple II and IIgs, the Lisa). You put disk image files (`.dsk`, `.image`, `.2mg`, `.po` and so on) on a FAT32 SD card, plug the card into the emulator, and the old machine sees real floppies and hard disks.

To keep up with a 1980s disk controller in real time, Floppy Emu reads disk images straight from the card's sectors. It expects **each image file to sit in one continuous run of clusters on the card**. A *fragmented* file (stored in several pieces scattered around the card) can cause errors, slow behaviour, or an image that won't mount. This matters most for larger hard disk images.

The trouble is that a Mac is very good at fragmenting a FAT32 card without you noticing:

- **Finder copies several files at once.** Their clusters get interleaved, so each file ends up in pieces.
- **macOS writes its own housekeeping files to the card while you copy:** Spotlight indexes, the `.fseventsd` change log, `.Trashes`, `.DS_Store`. These land between your files.
- **macOS adds a hidden `._` file next to every file and folder** you put on a FAT volume. It holds Mac-only metadata (these days at least the `com.apple.provenance` attribute). Even with resource-fork copying turned off, you can't stop this.
- **Deleting or replacing files leaves gaps.** The next large file you copy is split across them.
- **macOS has no FAT defragmenter.** Disk Utility can't check whether a file is fragmented, let alone fix it.

The reliable fix is well known: **erase the card, then copy everything back one file at a time on a quiet volume.** Doing that by hand every time you add a disk image is tedious and easy to get wrong. You also never actually *know* whether it worked. This project automates the whole procedure and then **proves** the result by reading the card's file allocation table directly.

## What it does

When an SD card named **`FLOPPY_EMU`** is inserted:

1. **Asks you to confirm** with Touch ID, or the admin password if Touch ID isn't set up. Nothing touches the card until you approve.
2. **Erases the card** as FAT32 with an MBR partition map (`diskutil eraseDisk FAT32 FLOPPY_EMU MBRFormat …`), so all free space is one empty run.
3. **Quiets the volume** before copying: Spotlight indexing is turned off (`.metadata_never_index`, `mdutil -i off`), `.fseventsd` logging is disabled (`no_log`), and `.Trashes` is replaced by a file so no Trash folder can be created. It then waits until the card has gone quiet (no change for 3 seconds) before copying the first file. Spotlight's small `.Spotlight-V100` folder is left alone rather than deleted, since deleting it only makes Spotlight rebuild it mid-copy. Floppy Emu ignores dot folders.
4. **Creates every folder first, then copies files one at a time**, in sorted order, with nothing else writing. On a freshly erased card, the FAT driver hands out clusters in order, so each file lands in one piece. Extended attributes and resource forks are not copied (`cp -X`, `COPYFILE_DISABLE=1`), and `.DS_Store` files are skipped.
5. **Checks the card.** The card is unmounted and its raw device is read directly. The checker parses the FAT32 boot sector, the FAT and every directory (including long file names), and confirms that each file's cluster chain is one contiguous run of the expected length. Hidden dot files are ignored, since Floppy Emu doesn't use them.
6. **Repairs split files.** Even with the volume quieted, macOS can write a small housekeeping file in the background, and on a slow SD card that write can land in the middle of a file being copied, splitting it in two. If the check finds a split file, the app recopies just that file into the free space after everything else, where it lands in one piece, swaps it in, and checks again (up to two rounds).
7. **Removes the `._` files** macOS added, but only *after* every file is written and repaired. Deleting them leaves small holes, and a file copied after that could be split across them.
8. **Checks again and ejects the card** if everything passed. Otherwise it lists exactly which files are still fragmented, and offers **Retry Sync**.

If no Disk Library is set yet, or it's empty, inserting a card **imports** it instead: you choose where to create a local Disk Library, the card's contents are copied into it, and that folder is remembered for future syncs.

## Project layout

```
FloppyEmuSync/
├── README.md
├── LICENSE                     MIT License
├── build.zsh                   builds the app (no Xcode project needed)
├── make_floppy_emu_sd.zsh      the standalone script (erase, copy, verify)
├── App/                        the menu bar app (Swift, AppKit + SwiftUI)
│   ├── main.swift                menu bar item and menu
│   ├── Controller.swift          card detection, sync and import workflows, settings
│   ├── AboutWindow.swift         About window
│   ├── LoginItem.swift           Launch at Login (a per-user LaunchAgent)
│   ├── StatusView.swift          live status at the top of the menu
│   ├── IconAnimator.swift        the animated menu bar icon during a sync
│   └── Privileged.swift          Touch ID, admin authorization, setup, running the checker
├── Helper/                     floppyemu-verify, the read-only root checker
│   ├── main.swift                safety checks and output format
│   └── Verifier.swift            FAT32 parser and contiguity check
├── docs/screenshots/           images used by this README
├── Icon/
│   ├── make_icon.swift           draws the app icon in code
│   ├── AppIcon.icns              generated
│   └── AppIcon.png               generated (used by this README)
└── build/                      build output (not committed)
    └── Floppy Emu Sync.app
```

The app runs the same `make_floppy_emu_sd.zsh` (bundled inside it) for the erase and copy, so the script and the app never disagree about how a card is written.

## Requirements

- macOS 14 Sonoma or later (Apple silicon or Intel).
- Xcode, or the Xcode Command Line Tools, to build: it needs `swiftc`, `swift`, `codesign`, `iconutil` and `sips`.
- An SD card reader and a card for your Floppy Emu, **named `FLOPPY_EMU`**. If it has another name, rename it once in Finder or Disk Utility. The name is how the app recognises the card, and it is what the card gets named again when it's erased.
- For the standalone script's built-in check: `python3`, which comes with the Xcode Command Line Tools. The app doesn't need Python.

## Building

```sh
git clone https://github.com/kevinaltree/FloppyEmuSync.git
cd FloppyEmuSync
./build.zsh
open "build/Floppy Emu Sync.app"
```

This produces `build/Floppy Emu Sync.app`. Move it to `/Applications` if you like; it doesn't depend on the repository after it's built. The build:

- Compiles the app and the `floppyemu-verify` helper with `swiftc`.
- Bundles the script and the license.
- Draws the icon (only when `Icon/make_icon.swift` has changed).
- Writes `Info.plist`.
- Signs everything **ad hoc** (`codesign --sign -`).

The version, build number and author shown in the About dialog are set at the top of `build.zsh`. The build number is the date and time of the build.

Ad hoc signing is fine for running on your own Mac. To give the app to other people without Gatekeeper warnings, you'd need to sign it with a Developer ID and notarize it.

## Using the app

### First launch

Open `Floppy Emu Sync.app`. It runs in the menu bar (SD card icon), not the Dock. Because it's ad hoc signed, macOS may ask you to confirm opening it, in **System Settings → Privacy & Security**. The first time it touches the card, macOS also asks for permission to access removable volumes. Allow it.

Click the menu bar icon to open its menu:

<p align="center">
  <img src="docs/screenshots/menu.png" width="360" alt="The Floppy Emu Sync menu with a FLOPPY_EMU card inserted">
</p>

- **Status** at the top: the current step, or the result of the last sync. It updates live while the menu is open. While files are copied it shows a progress bar, a count (e.g. *412 of 868*) and the file being copied. After a failed check it lists the files that are still split.
- **The card:** whether it's inserted, its disk identifier and size.
- **Your Disk Library's location** (hover for the full path).
- **Sync Card Now** (⌘S), or **Import Card…** if there's no Disk Library yet.
- **Retry Sync** (⌘R), shown only after a failed fragmentation check. It erases the card and copies everything again, after asking for Touch ID again.
- **Eject FLOPPY_EMU** (⌘E), to eject the card without going to the Finder. It's unavailable while a sync or import is running.
- **Choose Disk Library…** (⌘O) and **Show Disk Library in Finder**.
- **Set Up Touch ID…** (or **Update…** / **Remove…**) and **Launch at Login**.
- **About Floppy Emu Sync**, **Show Log** (⌘L) and **Quit**.

### While a sync runs

<table align="center">
  <tr>
    <td align="center"><img src="docs/screenshots/menubar-idle.png" width="88" alt="The menu bar icon: an SD card"></td>
    <td align="center"><img src="docs/screenshots/menubar-syncing.gif" width="88" alt="The menu bar icon while syncing: the SD card with a turning sync badge"></td>
  </tr>
  <tr>
    <td align="center">Waiting for a card</td>
    <td align="center">Syncing</td>
  </tr>
</table>

The menu bar icon animates while a sync or import is running: a small sync badge turns in the corner of the SD card (it stays still if **Reduce Motion** is on in Accessibility settings). Open the menu at any time to see the current step and progress. When the run ends you get a notification, and the icon returns to the SD card, or changes to a warning sign if the sync failed.

<p align="center">
  <img src="docs/screenshots/syncing.png" width="360" alt="The menu during a sync, showing the copy progress bar and the file being copied">
</p>

### Your Disk Library

Your *Disk Library* is the folder on your Mac that holds your disk images. It's the master copy of your card: whatever is in it, organised in whatever folders you like, is exactly what ends up on the card. Choose it with **Choose Disk Library…** in the menu. The choice is saved.

If no Disk Library is set, or it's empty or missing, inserting the card starts an **import** instead of a sync:

1. You're asked where to create the Disk Library (suggested name: *Floppy Emu Disk Library*).
2. Everything visible on the card is copied into it, keeping its folder structure. Hidden files and Windows' *System Volume Information* folder are skipped.
3. That folder becomes your Disk Library.

The import refuses folders that already contain files, and checks there's enough free space before starting. It **doesn't change the card**, and ejects it when the import finishes. Reinsert the card to sync it: that rewrites it unfragmented from the new Disk Library.

### Syncing

Insert the `FLOPPY_EMU` card and approve the Touch ID (or password) prompt that appears. The menu bar icon animates while the app erases the card, copies, checks and ejects; open the menu to follow along. You get a notification at the end. When it says the card is ready, it has already been ejected, so you can take it straight to your Floppy Emu.

A few details:

- **A card that's already inserted when the app starts** is never erased automatically. Use **Sync Card Now**.
- **After a sync, the same card won't trigger again** until it's removed and reinserted.
- **Cancelling the Touch ID or password prompt** leaves the card untouched.
- **If the check fails**, the card stays mounted, the menu's status line lists the fragmented files (the log has them too), and the menu bar icon turns into a warning sign. Choose **Retry Sync** from the menu to erase the card and copy everything again (it asks for Touch ID again first). See [Troubleshooting](#troubleshooting) if it keeps failing.

### Touch ID (optional, recommended)

Reading the card's raw device for the check requires root. Out of the box, each sync asks for your **admin password**: that one approval both confirms the erase and starts the checker as root, which is then reused at the end of the sync.

macOS only offers a password for that kind of admin prompt. To approve syncs with **Touch ID** instead, choose **Set Up Touch ID…** in the menu and enter your password once. Setup installs two things:

| File | What it is |
|---|---|
| `/Library/PrivilegedHelperTools/local.floppyemu.verify` | the checker, owned by root, so it can't be replaced without admin rights |
| `/etc/sudoers.d/local-floppyemu-sync` | one rule letting *your* account run *only that checker* as root without a password (validated with `visudo` before it's installed) |

After that, each sync shows a real Touch ID prompt, and the final check runs without asking again:

<p align="center">
  <img src="docs/screenshots/touch-id.png" width="300" alt="The Touch ID prompt: Floppy Emu Sync is trying to erase the SD card FLOPPY_EMU">
</p>

Because the checker can run without a password, it's deliberately limited. It only reads, and it refuses anything that isn't:
- a disk partition,
- on a removable disk (and never `disk0` or `disk1`),
- holding a FAT32 volume labelled `FLOPPY_EMU`.

All it outputs is file names and fragment counts.

**Remove Touch ID Setup…** in the menu removes both files. You can also do it by hand:

```sh
sudo rm /etc/sudoers.d/local-floppyemu-sync /Library/PrivilegedHelperTools/local.floppyemu.verify
```

If you rebuild the app and the checker has changed, the menu offers **Update Touch ID Setup…**. Until you update it, syncs fall back to the password prompt.

### Logs and settings

- **Log:** `~/Library/Logs/FloppyEmuSync.log` (**Show Log** in the menu). It records every file copied and the full check report.
- **Saved Disk Library:** `defaults read local.floppyemu.sync diskLibraryPath`
- **Launch at Login:** a toggle in the menu. It writes a small LaunchAgent, `~/Library/LaunchAgents/local.floppyemu.sync.login.plist`, that opens the app when you log in. macOS lists it under **System Settings → General → Login Items**. Apple's newer login-item API (`SMAppService`) refuses ad hoc signed apps, so the app uses the older LaunchAgent method. If you move the app, it updates the LaunchAgent the next time it starts.

## Using the script directly

`make_floppy_emu_sd.zsh` does the same erase, copy and check from Terminal, with no app needed:

```sh
./make_floppy_emu_sd.zsh --library ~/Disks  # erase, copy ~/Disks, verify, eject
./make_floppy_emu_sd.zsh                    # same, using ./library next to the script
./make_floppy_emu_sd.zsh --verify-only      # just check a card that's already written
./make_floppy_emu_sd.zsh --no-verify        # skip the check (no sudo needed)
./make_floppy_emu_sd.zsh --yes              # don't pause before erasing
./make_floppy_emu_sd.zsh --no-eject         # leave the card mounted at the end
./make_floppy_emu_sd.zsh --keep-appledouble  # don't delete the "._" files yet
./make_floppy_emu_sd.zsh --repair "/Utilities/After Dark.dsk"   # recopy a split file in place
./make_floppy_emu_sd.zsh --cleanup          # delete "._" and .DS_Store files
```

Without `--library`, the source is a `library` folder next to the script. (`--staging`, the option's old name, still works.) It's listed in `.gitignore`, as are common disk image file types, so your images are never committed by accident.

The script shows the disk layout, source and target, then waits for **Enter** before erasing. Press Ctrl-C to cancel. The check at the end asks for your password through `sudo`.

## Safety

Erasing the wrong disk would be very bad, so both the app and the script check before writing anything:

- The card is found **only** by the volume name `FLOPPY_EMU`. With no such volume mounted, nothing happens.
- They refuse `disk0` and `disk1`, any disk that isn't removable or external, and anything larger than 256 GB.
- They check that the Disk Library will fit on the card first.
- Nothing is erased without confirmation: Touch ID or password in the app, Enter in the script.

Still: **anything on a card named `FLOPPY_EMU` is erased when you sync it.** Your Disk Library is the master copy; keep your disk images there, and back them up.

## Troubleshooting

- **"Fragmentation check failed".** The app has already tried recopying the split files twice, so something is writing to the card repeatedly. Use **Retry Sync**: each sync starts from a freshly erased card. If it keeps failing, something else is writing to the card during the copy, such as a backup or sync tool, or antivirus software. Exclude the volume from it.
- **Nothing happens when I insert the card.** Check that the card is named exactly `FLOPPY_EMU`, and that it was removed and reinserted after the last sync.
- **No Touch ID prompt, only a password.** Run **Set Up Touch ID…**. If it's set up, check the menu: it may be offering **Update Touch ID Setup…** after a rebuild.
- **The import asks where to create the Disk Library every time.** The folder you chose is empty or was moved. Choose your real Disk Library with **Choose Disk Library…**.
- **Cards larger than 32 GB.** macOS formats them as FAT32 too. Floppy Emu's own documentation lists which cards it supports.

## Limitations

- The volume name `FLOPPY_EMU` is fixed in the code (`volumeName` in `Controller.swift`, `expectedLabel` in `Helper/main.swift`, `VOLNAME` in the script).
- Every sync rewrites the whole card. That's the point (it's what guarantees no fragmentation), but a large card takes a few minutes.
- The password-prompt path uses `AuthorizationExecuteWithPrivileges`, an old API that Apple deprecated long ago but still ships. The Touch ID path doesn't depend on it after setup.

## License

Floppy Emu Sync is open source under the [MIT License](LICENSE). Copyright © 2026 Kevin Altree.

You may use, copy, modify and distribute it freely, including in commercial and closed-source projects, as long as you keep the copyright and license notice.

## Acknowledgements

[Floppy Emu](https://www.bigmessowires.com/floppy-emu/) is designed and sold by Big Mess o' Wires. This project is an independent tool written for use with it, and is not affiliated with or endorsed by Big Mess o' Wires. Apple, Macintosh, Mac and macOS are trademarks of Apple Inc.
