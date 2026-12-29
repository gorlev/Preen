#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds Preen for the iPhone and packs it, unsigned, into
# build/mobile/PreenMobile.ipa. The Mac app copies that file into its resources
# when it exists (see project.yml) and signs it when the user installs it.
# Without the file the Mac app builds the same and hides the feature.
#
# Usage: scripts/build-mobile.sh
#   PREEN_MOBILE_VERSION=x.y.z  for a release of the iPhone app alone
# Needs Xcode with the iOS SDK, xcodegen and the Rust target aarch64-apple-ios.
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"

BUNDLE_ID=com.preen.mobile
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/mobile"
IPA="$OUT/PreenMobile.ipa"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

# A failed build must not leave an old app for the next Mac build to pick up.
mkdir -p "$OUT"
rm -f "$IPA"

[ -x "$ROOT/scripts/build-openssl-ios.sh" ] && "$ROOT/scripts/build-openssl-ios.sh"

# Tells builds of the same version apart, on the phone and on the Mac.
BUILD_NUMBER="$(date -u +%Y%m%d%H%M)"
# The version of the Mac app, which has this app with it.
VERSION="${PREEN_MOBILE_VERSION:-$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' "$ROOT/project.yml")}"
[ -n "$VERSION" ] || { echo "No MARKETING_VERSION in project.yml"; exit 1; }

# Stripping removes the debug map, which names files of the build machine.
cd "$ROOT/PreenMobile"
xcodegen generate --quiet
if ! xcodebuild -project PreenMobile.xcodeproj -scheme PreenMobile -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$OUT/DerivedData" \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=all \
    build >"$OUT/build.log" 2>&1; then
    tail -40 "$OUT/build.log"
    echo "The build failed; the full log is in build/mobile/build.log"
    exit 1
fi

APP="$OUT/DerivedData/Build/Products/Release-iphoneos/Preen.app"
[ -d "$APP" ] || { echo "Build failed: $APP not found"; exit 1; }
FOUND="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
if [ "$FOUND" != "$BUNDLE_ID" ]; then
    echo "The app has the bundle id $FOUND instead of $BUNDLE_ID"
    exit 1
fi
"$ROOT/scripts/check.sh" --leaks "$APP"

mkdir "$STAGING/Payload"
cp -R "$APP" "$STAGING/Payload/"
(cd "$STAGING" && zip -qryX PreenMobile.ipa Payload)
mv "$STAGING/PreenMobile.ipa" "$IPA"
echo "Wrote build/mobile/PreenMobile.ipa ($(du -h "$IPA" | cut -f1 | tr -d ' '))"
