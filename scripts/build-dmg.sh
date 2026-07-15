#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds a Release Preen.app and packages it into a distributable .dmg.
# Usage: scripts/build-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"

echo "==> Generating project"
xcodegen generate >/dev/null

echo "==> Building Release (ad-hoc signed)"
xcodebuild -project Preen.xcodeproj -scheme Preen -configuration Release \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES \
  build >/dev/null

APP="build/Build/Products/Release/Preen.app"
[ -d "$APP" ] || { echo "Build failed: $APP not found"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")

echo "==> Packaging Preen-$VERSION.dmg"
STAGING=$(mktemp -d)
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"   # drag-to-install target
DMG="Preen-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Preen $VERSION" -srcfolder "$STAGING" \
  -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGING"

echo "==> Done: $DMG ($(du -h "$DMG" | cut -f1))"
echo "    This app is not notarized; first launch needs right-click -> Open."
