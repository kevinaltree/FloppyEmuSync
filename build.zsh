#!/usr/bin/env zsh
# Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
# Builds build/Floppy Emu Sync.app (ad-hoc signed).
#   App/     the menu bar app
#   Helper/  floppyemu-verify, the read-only root fragmentation checker
# The copy script (make_floppy_emu_sd.zsh) is bundled into the app.
emulate -L zsh
setopt err_exit pipe_fail

HERE=${0:A:h}
APP="$HERE/build/Floppy Emu Sync.app"
TARGET="$(uname -m)-apple-macos14"

# Shown in the About dialog
VERSION="2.1"
BUILD=$(date +%Y%m%d.%H%M)          # build number = build date and time
AUTHOR="Kevin Altree"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -target $TARGET \
  "$HERE"/Helper/*.swift -o "$APP/Contents/MacOS/floppyemu-verify"

swiftc -O -swift-version 5 -target $TARGET \
  -framework AppKit -framework SwiftUI -framework Security -framework LocalAuthentication \
  -framework UserNotifications \
  "$HERE"/App/*.swift -o "$APP/Contents/MacOS/FloppyEmuSync"

cp "$HERE/make_floppy_emu_sd.zsh" "$APP/Contents/Resources/"
cp "$HERE/LICENSE" "$APP/Contents/Resources/LICENSE.txt"

# App icon: drawn by Icon/make_icon.swift; regenerated only when that changes.
ICNS="$HERE/Icon/AppIcon.icns"
if [[ ! -f $ICNS || "$HERE/Icon/make_icon.swift" -nt $ICNS ]]; then
  print "Drawing app icon..."
  TMP=$(mktemp -d)
  swift "$HERE/Icon/make_icon.swift" "$TMP/icon.png" >/dev/null
  mkdir "$TMP/AppIcon.iconset"
  for sz in 16 32 128 256 512; do
    sips -z $sz $sz "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${sz}x${sz}.png" >/dev/null
    sips -z $((sz*2)) $((sz*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o "$ICNS"
  rm -rf "$TMP"
fi
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"

xml_escape() { local s=${1//&/&amp;}; s=${s//</&lt;}; print -r -- ${s//>/&gt;} }

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>FloppyEmuSync</string>
  <key>CFBundleIdentifier</key><string>local.floppyemu.sync</string>
  <key>CFBundleName</key><string>Floppy Emu Sync</string>
  <key>CFBundleDisplayName</key><string>Floppy Emu Sync</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) $(xml_escape "$AUTHOR"). Released under the MIT License.</string>
  <key>FESAuthor</key><string>$(xml_escape "$AUTHOR")</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSRemovableVolumesUsageDescription</key><string>Floppy Emu Sync copies files between your Disk Library and the FLOPPY_EMU SD card.</string>
</dict>
</plist>
EOF

codesign --force --sign - "$APP/Contents/MacOS/floppyemu-verify"
codesign --force --sign - "$APP"
print "Built: $APP"
