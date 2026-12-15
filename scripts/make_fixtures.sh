#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/fixtures
say -v Tingting -o build/fixtures/cue.aiff 'Adam，你在吗？请你说一下进度。'
say -v Samantha -o build/fixtures/cue-en.aiff 'Adam, are you there? Can you give us an update?'
afw=/usr/bin/afconvert
"$afw" -f WAVE -d LEI16@16000 -c 1 build/fixtures/cue.aiff build/fixtures/cue.wav
"$afw" -f WAVE -d LEI16@16000 -c 1 build/fixtures/cue-en.aiff build/fixtures/cue-en.wav
