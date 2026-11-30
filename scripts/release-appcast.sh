#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Signs a release disk image with Sparkle's EdDSA key and adds it to the
# appcast that Preen checks for updates (site/appcast.xml).
#
# Usage: scripts/release-appcast.sh [Preen-x.y.z.dmg]
#
# The private key is read from the login Keychain (created once with
# Sparkle's generate_keys, see docs/RELEASING.md); it is never written to disk.
# Environment:
#   SPARKLE_ACCOUNT  Keychain account of the signing key (default: preen)
#   SPARKLE_BIN      folder with Sparkle's sign_update and generate_keys
#                    (default: found in the build folder after a build)
set -euo pipefail
cd "$(dirname "$0")/.."

REPO_URL="https://github.com/gorlev/Preen"
APPCAST="site/appcast.xml"
MARKER="<!-- Releases, newest first."
ACCOUNT="${SPARKLE_ACCOUNT:-preen}"

die() { echo "error: $*" >&2; exit 1; }

# Sparkle's command line tools come with the Swift package's binary artifact.
if [ -z "${SPARKLE_BIN:-}" ]; then
  for dir in build/SourcePackages/artifacts/sparkle/Sparkle/bin \
             build/dd/SourcePackages/artifacts/sparkle/Sparkle/bin; do
    [ -x "$dir/sign_update" ] && SPARKLE_BIN="$dir" && break
  done
fi
[ -n "${SPARKLE_BIN:-}" ] && [ -x "$SPARKLE_BIN/sign_update" ] \
  || die "Sparkle tools not found; run scripts/build-dmg.sh first or set SPARKLE_BIN"

if [ $# -ge 1 ]; then
  DMG="$1"
else
  DMG=$(ls -t Preen-*.dmg 2>/dev/null | head -1 || true)
fi
[ -n "$DMG" ] && [ -f "$DMG" ] || die "disk image not found; usage: $0 Preen-x.y.z.dmg"
[ -f "$APPCAST" ] || die "$APPCAST not found"
grep -qF "$MARKER" "$APPCAST" || die "$APPCAST has no '$MARKER' line"

echo "==> Reading the app in $DMG"
MOUNT=$(mktemp -d)
trap 'hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || true; rmdir "$MOUNT" 2>/dev/null || true' EXIT
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" >/dev/null
PLIST="$MOUNT/Preen.app/Contents/Info.plist"
[ -f "$PLIST" ] || die "Preen.app not found in $DMG"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }
VERSION=$(plist CFBundleShortVersionString)
BUILD=$(plist CFBundleVersion)
MIN_OS=$(plist LSMinimumSystemVersion)
APP_KEY=$(plist SUPublicEDKey)
codesign --verify --deep --strict "$MOUNT/Preen.app" || die "Preen.app has an invalid code signature"
hdiutil detach "$MOUNT" -quiet
[ -n "$VERSION" ] && [ -n "$BUILD" ] || die "version not found in Info.plist"

# An update signed with a key the installed app does not know would be
# rejected by every user, so compare before publishing anything.
KEYCHAIN_KEY=$("$SPARKLE_BIN/generate_keys" --account "$ACCOUNT" -p 2>/dev/null || true)
[ -n "$KEYCHAIN_KEY" ] || die "no Sparkle key for account '$ACCOUNT' in the login Keychain"
[ "$APP_KEY" = "$KEYCHAIN_KEY" ] \
  || die "SUPublicEDKey in the app does not match the Keychain key for '$ACCOUNT'"

if grep -q "<sparkle:version>$BUILD</sparkle:version>" "$APPCAST"; then
  die "$APPCAST already has an entry for build $BUILD"
fi

echo "==> Signing $DMG ($VERSION, build $BUILD)"
# Prints: sparkle:edSignature="..." length="..."
SIGNATURE=$("$SPARKLE_BIN/sign_update" --account "$ACCOUNT" "$DMG")
[[ "$SIGNATURE" == sparkle:edSignature=* ]] || die "sign_update failed: $SIGNATURE"

# Release notes: this version's section of the changelog, shown as Markdown
# in the update window.
NOTES=$(awk -v v="$VERSION" '
  $0 ~ "^## \\[" v "\\]" { on = 1; next }
  on && /^## \[/ { exit }
  on && /^\[.*\]: / { exit }
  on { print }
' CHANGELOG.md | sed -e '/./,$!d')
[ -n "$NOTES" ] || echo "   (no changelog section for $VERSION; the entry has no notes)"

PUB_DATE=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")
TAG="v$VERSION"
ITEM=$(mktemp)
cat >"$ITEM" <<XML
    <item>
      <title>Preen $VERSION</title>
      <pubDate>$PUB_DATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${MIN_OS:-14.0}</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <sparkle:fullReleaseNotesLink>$REPO_URL/releases/tag/$TAG</sparkle:fullReleaseNotesLink>
      <description sparkle:format="markdown"><![CDATA[
$NOTES
]]></description>
      <enclosure url="$REPO_URL/releases/download/$TAG/$(basename "$DMG")" type="application/octet-stream" $SIGNATURE/>
    </item>
XML

echo "==> Adding the entry to $APPCAST"
# Newest entry goes right below the marker comment.
awk -v marker="$MARKER" -v item="$ITEM" '
  { print }
  index($0, marker) { while ((getline line < item) > 0) print line }
' "$APPCAST" >"$APPCAST.tmp"
mv "$APPCAST.tmp" "$APPCAST"
rm -f "$ITEM"
xmllint --noout "$APPCAST" || die "$APPCAST is not valid XML"

echo "==> Done. Upload $(basename "$DMG") to the $TAG release, then commit $APPCAST;"
echo "    Preen picks up the update once the site is deployed."
