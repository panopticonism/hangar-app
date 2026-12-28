#!/bin/bash
# Installs the latest release of Hangar in ~/Applications, or updates it.
set -euo pipefail

# In a function, so nothing runs if the download of this script is cut short
main() {
  local url="${HANGAR_ZIP:-https://github.com/panopticonism/hangar-app/releases/latest/download/Hangar.zip}"
  local dest="$HOME/Applications/Hangar.app"
  [[ "$(uname)" == Darwin ]] || { echo "Hangar is a Mac app." >&2; exit 1; }
  [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ]] || { echo "Hangar needs macOS 14 or later." >&2; exit 1; }

  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  echo "Downloading Hangar"
  curl -fsSL "$url" -o "$tmp/Hangar.zip"
  ditto -x -k "$tmp/Hangar.zip" "$tmp"
  codesign --verify --deep --strict "$tmp/Hangar.app"

  mkdir -p "$HOME/Applications"
  rm -rf "$dest.new"
  ditto "$tmp/Hangar.app" "$dest.new"
  rm -rf "$dest"
  mv "$dest.new" "$dest"

  echo "Installed Hangar $(defaults read "$dest/Contents/Info" CFBundleShortVersionString) in ~/Applications"
  if pgrep -qf "$dest/Contents/MacOS/Hangar"; then echo "Quit and reopen Hangar to use it."; else open "$dest"; fi
}

main
