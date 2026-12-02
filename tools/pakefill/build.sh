#!/bin/sh
# Build PakeFill.app next to this script (or into the directory given as $1).
# Needs the Xcode command line tools (swiftc, codesign). macOS only.
set -eu
src="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$src/build}"
app="$out/PakeFill.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$src/Info.plist" "$app/Contents/Info.plist"
swiftc -O -swift-version 5 "$src/main.swift" -o "$app/Contents/MacOS/PakeFill"
codesign --force -s - "$app"
echo "Built $app"
