#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the unit tests of Preen for the iPhone in the simulator.
#
# Usage: scripts/test-mobile.sh [simulator id]
# Without an id it takes an iPhone with the newest iOS. Needs Xcode with an iOS
# simulator, xcodegen, the Rust target aarch64-apple-ios-sim and the libraries
# of scripts/build-openssl-ios.sh.
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

SIMULATOR="${1:-$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version = re.search(r"\.iOS-([\d-]+)$", runtime)
    phones = [device for device in devices if device["name"].startswith("iPhone")]
    if version and phones:
        found.append(([int(part) for part in version[1].split("-")], phones[0]["udid"]))
print(max(found)[1] if found else "")
')}"
[ -n "$SIMULATOR" ] || { echo "No iPhone simulator is installed."; exit 1; }

cd "$ROOT/PreenMobile"
xcodegen generate --quiet
# One simulator is enough; clones of it take longer to start than the tests run.
xcodebuild -project PreenMobile.xcodeproj -scheme PreenMobile \
    -destination "platform=iOS Simulator,id=$SIMULATOR" -parallel-testing-enabled NO \
    -derivedDataPath "$ROOT/build/mobile-tests" test
