#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the hooking library Preen adds to apps with tweaks, from ElleKit's
# source, and writes it to Preen/Vendor/ElleKit. The result is committed, so
# this is only needed to move to another ElleKit version.
#
# Usage: scripts/build-ellekit.sh
# Needs Xcode with the iOS SDK.
set -euo pipefail

REPO=https://github.com/tealbathingsuit/ellekit
VERSION=1.2
COMMIT=9211644
MIN_IOS=15.0

OUT="$(cd "$(dirname "$0")/.." && pwd)/Preen/Vendor/ElleKit"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git clone --quiet "$REPO" "$WORK/ellekit"
cd "$WORK/ellekit"
git checkout --quiet "$COMMIT"

# Sideloaded apps always run as arm64. The prefix maps keep the build
# machine's paths out of the binary.
if ! xcodebuild -project ellekit.xcodeproj -scheme ellekit -configuration Release \
    -destination 'generic/platform=iOS' BUILD_DIR="$PWD/build" \
    ARCHS=arm64 IPHONEOS_DEPLOYMENT_TARGET="$MIN_IOS" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
    OTHER_SWIFT_FLAGS="-file-prefix-map $PWD=." \
    OTHER_CFLAGS="-ffile-prefix-map=$PWD=." >"$WORK/build.log" 2>&1; then
    tail -40 "$WORK/build.log"
    exit 1
fi

# Tweaks load the library as CydiaSubstrate.framework, whose API it provides.
mkdir -p "$OUT"
cp build/Release-iphoneos/libellekit.dylib "$OUT/CydiaSubstrate"
strip -x "$OUT/CydiaSubstrate"
install_name_tool -id @rpath/CydiaSubstrate.framework/CydiaSubstrate "$OUT/CydiaSubstrate"
chmod 644 "$OUT/CydiaSubstrate"
cp LICENSE "$OUT/LICENSE"
cat > "$OUT/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>CydiaSubstrate</string>
	<key>CFBundleIdentifier</key>
	<string>app.preen.injected.CydiaSubstrate</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>ElleKit</string>
	<key>CFBundlePackageType</key>
	<string>FMWK</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$VERSION</string>
	<key>MinimumOSVersion</key>
	<string>$MIN_IOS</string>
</dict>
</plist>
PLIST
if grep -aqF -e "/Users/" -e "$WORK" "$OUT/CydiaSubstrate"; then
    echo "The library contains a path of this machine."
    exit 1
fi
echo "Wrote ElleKit $VERSION ($COMMIT) to Preen/Vendor/ElleKit"
