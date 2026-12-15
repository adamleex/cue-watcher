#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/module-cache 'build/Cue Watch.app/Contents/MacOS'
swiftc -swift-version 5 -O -module-cache-path "$PWD/build/module-cache" \
  -target "$(uname -m)-apple-macosx13.0" Sources/*.swift \
  -o 'build/Cue Watch.app/Contents/MacOS/CueWatch'
mkdir -p "build/Cue Watch.app/Contents/Resources"
cp Assets/CueWatch.icns "build/Cue Watch.app/Contents/Resources/CueWatch.icns"
cp Info.plist 'build/Cue Watch.app/Contents/Info.plist'
python3 sign_app.py 'build/Cue Watch.app'
printf 'Built: %s/build/Cue Watch.app\n' "$PWD"
