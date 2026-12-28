#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds a Release Preen.app and packages it into a nicely laid-out .dmg.
# Usage: scripts/build-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"

echo "==> Building Preen for the iPhone"
scripts/build-mobile.sh

echo "==> Generating project"
xcodegen generate >/dev/null

echo "==> Building Release (ad-hoc signed)"
xcodebuild -project Preen.xcodeproj -scheme Preen -configuration Release \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES \
  build >/dev/null

APP="build/Build/Products/Release/Preen.app"
[ -d "$APP" ] || { echo "Build failed: $APP not found"; exit 1; }
echo "==> Checking the third-party license list"
scripts/third_party_licenses.py --check --sparkle build/SourcePackages/checkouts/Sparkle

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
VOL="Preen $VERSION"
DMG="Preen-$VERSION.dmg"

echo "==> Staging"
STAGING=$(mktemp -d)
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

echo "==> Creating writable image"
RW=$(mktemp -u).dmg
hdiutil create -volname "$VOL" -srcfolder "$STAGING" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
DEV=$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | grep -E '^/dev/' | head -1 | awk '{print $1}')
MOUNT="/Volumes/$VOL"

echo "==> Arranging window (Finder)"
# Larger icons, a sensibly sized window, app on the left and Applications on the
# right so the drag target is obvious. Finder automation may need permission; if
# it fails the DMG is still produced with default layout.
osascript <<APPLESCRIPT 2>/dev/null || echo "   (skipped layout: Finder automation unavailable)"
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {300, 150, 840, 520}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set position of item "Preen.app" of container window to {150, 200}
    set position of item "Applications" of container window to {390, 200}
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT

sync
hdiutil detach "$DEV" >/dev/null || hdiutil detach "$DEV" -force >/dev/null

echo "==> Compressing"
rm -f "$DMG"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -f "$RW"
rm -rf "$STAGING"

echo "==> Done: $DMG ($(du -h "$DMG" | cut -f1))"
echo "    Not notarized; on first launch use System Settings > Privacy & Security > Open Anyway."
echo "    Architecture: $(lipo -archs "$APP/Contents/MacOS/Preen") (Apple Silicon only)"
echo "    Next: scripts/release-appcast.sh $DMG signs it for in-app updates (docs/RELEASING.md)."
