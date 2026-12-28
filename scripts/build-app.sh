#!/bin/bash
# Builds Hangar.app into build/. With --install, also copies it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Hangar
BIN="$(swift build -c release --show-bin-path)"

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

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications/Hangar.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST.new"
  ditto "$APP" "$DEST.new"
  rm -rf "$DEST"
  mv "$DEST.new" "$DEST"
  echo "Installed $DEST"
fi
