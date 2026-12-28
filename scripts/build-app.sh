#!/bin/bash
# Builds Hangar.app into build/. With --install, also copies it to ~/Applications.
# With --zip, builds it for Apple silicon and Intel and packs it as build/Hangar.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

# One at a time: Xcode 26 can't build SwiftTerm's plugin for both at once
ARCHS=("$(uname -m)")
if [[ "${1:-}" == "--zip" ]]; then ARCHS=(arm64 x86_64); fi
BINS=()
for a in "${ARCHS[@]}"; do
  swift build -c release --arch "$a" --product Hangar
  BIN="$(swift build -c release --arch "$a" --show-bin-path)"
  # Newer Xcodes build both in the same folder
  mkdir -p build
  cp "$BIN/Hangar" "build/Hangar-$a"
  BINS+=("build/Hangar-$a")
done

APP=build/Hangar.app
rm -rf "$APP.new"
mkdir -p "$APP.new/Contents/MacOS" "$APP.new/Contents/Resources"
cp Resources/Info.plist "$APP.new/Contents/"
lipo -create "${BINS[@]}" -output "$APP.new/Contents/MacOS/Hangar"
rm -f "${BINS[@]}"
cp Resources/menubar.png Resources/menubar-lit.png Resources/AppIcon.icns "$APP.new/Contents/Resources/"
cp .build/checkouts/SwiftTerm/LICENSE "$APP.new/Contents/Resources/SwiftTerm-LICENSE.txt"
for b in "$BIN"/*.bundle; do [[ -e "$b" ]] && ditto "$b" "$APP.new/Contents/Resources/$(basename "$b")"; done
codesign --force --sign - --identifier local.hangar.app "$APP.new"
rm -rf "$APP"
mv "$APP.new" "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--zip" ]]; then
  rm -f build/Hangar.zip
  ditto -c -k --keepParent "$APP" build/Hangar.zip
  lipo "$APP/Contents/MacOS/Hangar" -verify_arch arm64 x86_64
  echo "Packed build/Hangar.zip"
fi

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications/Hangar.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST.new"
  ditto "$APP" "$DEST.new"
  rm -rf "$DEST"
  mv "$DEST.new" "$DEST"
  echo "Installed $DEST"
fi
