#!/bin/bash
# Builds Hangar.app into build/. With --install, also copies it to ~/Applications.
# With --zip, builds it for Apple silicon and Intel and packs it as build/Hangar.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

FLAGS=(-c release)
if [[ "${1:-}" == "--zip" ]]; then FLAGS+=(--arch arm64 --arch x86_64); fi
swift build "${FLAGS[@]}" --product Hangar
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)"

APP=build/Hangar.app
rm -rf "$APP.new"
mkdir -p "$APP.new/Contents/MacOS" "$APP.new/Contents/Resources"
cp Resources/Info.plist "$APP.new/Contents/"
cp "$BIN/Hangar" "$APP.new/Contents/MacOS/"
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
