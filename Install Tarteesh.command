#!/bin/bash
# Builds Tarteesh on this Mac with Apple's Command Line Tools, puts it in your Applications folder, and makes Tarteesh.dmg.
# Double-click it, or in Terminal:  bash "Install Tarteesh.command"
# With --dmg-only it makes the disk image and installs nothing.
set -e
cd "$(dirname "$0")"
LOG="build-log.txt"

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "Apple's Command Line Tools are needed. Run:  xcode-select --install"
  exit 1
fi

echo "Building Tarteesh. This takes a few minutes."
sw_vers > "$LOG"; swift --version >> "$LOG" 2>&1
MINE="$(uname -m)"
if ! swift build -c release --arch "$MINE" --product Tarteesh >> "$LOG" 2>&1; then
  echo "The build stopped. The last lines were:"
  grep -E "error" "$LOG" | head -20
  echo "The full log is in $PWD/$LOG"
  exit 1
fi
PROGRAM="$(swift build -c release --arch "$MINE" --show-bin-path)/Tarteesh"
KIND="this kind of Mac only"

# For a copy to give away, build for the other kind of Mac too and join the two.
if [ "$1" = "--dmg-only" ]; then
  OTHER="x86_64"; [ "$MINE" = "x86_64" ] && OTHER="arm64"
  echo "Now building for the other kind of Mac."
  if swift build -c release --arch "$OTHER" --product Tarteesh >> "$LOG" 2>&1; then
    SECOND="$(swift build -c release --arch "$OTHER" --show-bin-path)/Tarteesh"
    mkdir -p build
    if xcrun lipo -create "$PROGRAM" "$SECOND" -output build/Tarteesh-both >> "$LOG" 2>&1; then
      PROGRAM="build/Tarteesh-both"; KIND="Apple silicon and Intel Macs"
    fi
  fi
fi

APP="build/Tarteesh.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$PROGRAM" "$APP/Contents/MacOS/Tarteesh"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
cp Packaging/Tarteesh.icns "$APP/Contents/Resources/Tarteesh.icns"
codesign --force --sign - "$APP" >> "$LOG" 2>&1

# A disk image made by this Mac: open it and drag Tarteesh to Applications.
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/Tarteesh.app"
ln -s /Applications "$STAGE/Applications"
cp "Packaging/How to open Tarteesh.txt" "$STAGE/How to open Tarteesh.txt"
if ! hdiutil create -volname Tarteesh -srcfolder "$STAGE" -ov -format UDZO Tarteesh.dmg >> "$LOG" 2>&1; then
  echo "The app was built, but the disk image was not. The reason is in $PWD/$LOG"
  [ "$1" = "--dmg-only" ] && exit 1
fi
rm -rf "$STAGE"

if [ "$1" = "--dmg-only" ]; then
  echo "Done. Your disk image is $PWD/Tarteesh.dmg"
  echo "It works on: $KIND"
  open -R Tarteesh.dmg
  exit 0
fi

DEST="$HOME/Applications"
mkdir -p "$DEST"
rm -rf "$DEST/Tarteesh.app"
cp -R "$APP" "$DEST/Tarteesh.app"
echo "Done. Tarteesh is in $DEST, and the disk image is $PWD/Tarteesh.dmg"
open "$DEST/Tarteesh.app"
