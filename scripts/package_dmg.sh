#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app='dist/Cue Watch.app'
[ -d "$app" ] || { echo 'Build the standalone package first.' >&2; exit 1; }
codesign --verify --deep --strict "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
mkdir -p release
staging=$(mktemp -d "${TMPDIR:-/tmp}/cue-watch-dmg.XXXXXX")
trap 'rm -rf "$staging"' EXIT
ditto "$app" "$staging/Cue Watch.app"
ln -s /Applications "$staging/Applications"
cp DISTRIBUTION.md "$staging/READ-ME-BEFORE-INSTALLING.md"
output="$PWD/release/Cue-Watch-${version}-arm64-test.dmg"
[ ! -e "$output" ] || { echo "Refusing to overwrite $output" >&2; exit 1; }
hdiutil create -volname 'Cue Watch' -srcfolder "$staging" -format UDZO -ov "$output"
hdiutil verify "$output"
(cd release && shasum -a 256 "$(basename "$output")" > "$(basename "$output").sha256")
echo "$output"
