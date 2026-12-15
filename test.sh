#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/module-cache
swiftc -module-cache-path "$PWD/build/module-cache" Sources/CueCore.swift Tests/main.swift -o build/core-tests
build/core-tests

swiftc -module-cache-path "$PWD/build/module-cache" Sources/ModelDownloads.swift Tests/ModelDownloadsTest.swift -o build/download-tests
build/download-tests
