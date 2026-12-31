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
# Ad-hoc signing pins the designated requirement to the binary's hash, so
# macOS dropped the Accessibility grant after every rebuild. Pin it to the
# bundle identifier instead; the grant then survives rebuilds.
# Read the identifier from Info.plist: a hard-coded one that differs makes the
# app fail its own requirement, and macOS switches the grant off again.
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
codesign --force -s - -r="designated => identifier \"$bundle_id\"" "$app"
codesign --verify --strict "$app"
echo "Built $app"
