#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Signs Preen for the iPhone with the key of the Mac app's updates and adds it
# to site/source.json, where Preen on the iPhone looks for new versions of
# itself and from which other tools can install it.
#
# Usage: scripts/release-ipa.sh [--ios-only]
#   --ios-only  a release of the iPhone app alone, with the tag ios-vX.Y.Z.
#               Without it the file belongs to the Mac release vX.Y.Z and has
#               to be the one inside that Preen.app.
#
# Takes build/mobile/PreenMobile.ipa (scripts/build-mobile.sh) and writes
# Preen-iOS-X.Y.Z.ipa to upload. The private key stays in the login Keychain.
# Environment: SPARKLE_ACCOUNT and SPARKLE_BIN, as in release-appcast.sh.
#   PREEN_NOTES  text about the version, shown before it is installed
set -euo pipefail
cd "$(dirname "$0")/.."

REPO_URL="https://github.com/gorlev/Preen"
IPA="build/mobile/PreenMobile.ipa"
export SOURCE="${PREEN_SOURCE_FILE:-site/source.json}"
ACCOUNT="${SPARKLE_ACCOUNT:-preen}"

die() { echo "error: $*" >&2; exit 1; }

IOS_ONLY=""
case "${1:-}" in
  "") ;;
  --ios-only) IOS_ONLY=1 ;;
  *) die "usage: $0 [--ios-only]" ;;
esac

if [ -z "${SPARKLE_BIN:-}" ]; then
  for dir in build/SourcePackages/artifacts/sparkle/Sparkle/bin \
             build/dd/SourcePackages/artifacts/sparkle/Sparkle/bin; do
    [ -x "$dir/sign_update" ] && SPARKLE_BIN="$dir" && break
  done
fi
[ -n "${SPARKLE_BIN:-}" ] && [ -x "$SPARKLE_BIN/sign_update" ] \
  || die "Sparkle tools not found; build the Mac app first or set SPARKLE_BIN"
[ -f "$IPA" ] || die "$IPA not found; run scripts/build-mobile.sh first"

if [ -z "$IOS_ONLY" ]; then
  # Otherwise the Mac would offer its own build as another version.
  cmp -s "$IPA" "build/Build/Products/Release/Preen.app/Contents/Resources/PreenMobile.ipa" \
    || die "$IPA is not the one in the Mac app; run scripts/build-dmg.sh again or use --ios-only"
fi

PLIST=$(mktemp)
trap 'rm -f "$PLIST"' EXIT
unzip -p "$IPA" Payload/Preen.app/Info.plist >"$PLIST" || die "Preen.app not found in $IPA"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST"; }
[ "$(plist CFBundleIdentifier)" = "com.preen.mobile" ] || die "$IPA is not Preen for the iPhone"
VERSION=$(plist CFBundleShortVersionString)
BUILD=$(plist CFBundleVersion)
MIN_OS=$(plist MinimumOSVersion)

# A file signed with a key the installed copies do not know would be refused
# by all of them.
KEYCHAIN_KEY=$("$SPARKLE_BIN/generate_keys" --account "$ACCOUNT" -p 2>/dev/null || true)
[ -n "$KEYCHAIN_KEY" ] || die "no Sparkle key for account '$ACCOUNT' in the login Keychain"
grep -qF "publicKey = \"$KEYCHAIN_KEY\"" Preen/Services/PhoneAppFeed.swift \
  || die "the key in PhoneAppFeed.swift does not match the Keychain key for '$ACCOUNT'"

echo "==> Signing Preen for the iPhone $VERSION, build $BUILD"
SIGNATURE=$("$SPARKLE_BIN/sign_update" --account "$ACCOUNT" -p "$IPA")
[ -n "$SIGNATURE" ] || die "sign_update printed no signature"
"$SPARKLE_BIN/sign_update" --account "$ACCOUNT" --verify "$IPA" "$SIGNATURE" || die "the signature does not match"

TAG="v$VERSION"
[ -z "$IOS_ONLY" ] || TAG="ios-v$VERSION"
FILE="Preen-iOS-$VERSION.ipa"
export VERSION BUILD MIN_OS SIGNATURE
export SIZE="$(stat -f %z "$IPA")"
export URL="$REPO_URL/releases/download/$TAG/$FILE"
export NOTES="${PREEN_NOTES:-}"

echo "==> Adding the version to $SOURCE"
python3 - <<'PY'
import datetime, json, os, re, sys

env = os.environ
path = env["SOURCE"]
site = "https://gorlev.github.io/Preen/"
bundle = "com.preen.mobile"


def numbers(text):
    return [int(part) for part in re.findall(r"\d+", text)]


try:
    with open(path, encoding="utf-8") as file:
        source = json.load(file)
except FileNotFoundError:
    source = {
        "name": "Preen",
        "identifier": "com.preen.source",
        "subtitle": "Preen for iPhone and iPad",
        "website": site,
        "iconURL": site + "assets/icon-512.png",
        "tintColor": "#5A6CF2",
        "apps": [{
            "name": "Preen",
            "bundleIdentifier": bundle,
            "developerName": "Gorlev",
            "subtitle": "Renew and install your apps on the iPhone",
            "localizedDescription": "Signs, installs and renews your own apps on the iPhone or iPad over Wi-Fi, "
                                    "with a free or paid Apple ID or your own certificate. Free and open source.",
            "iconURL": site + "assets/icon-512.png",
            "tintColor": "#5A6CF2",
            "versions": [],
        }],
        "news": [],
    }

versions = next(app for app in source["apps"] if app["bundleIdentifier"] == bundle)["versions"]
new = (numbers(env["VERSION"]), numbers(env["BUILD"]))
for known in versions:
    if (numbers(known["version"]), numbers(known["buildVersion"])) >= new:
        sys.exit(f"error: {path} already has {known['version']} (build {known['buildVersion']})")

entry = {
    "version": env["VERSION"],
    "buildVersion": env["BUILD"],
    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "downloadURL": env["URL"],
    "size": int(env["SIZE"]),
    "minOSVersion": env["MIN_OS"],
    "edSignature": env["SIGNATURE"],
}
if env["NOTES"].strip():
    entry["localizedDescription"] = env["NOTES"].strip()
versions.insert(0, entry)

with open(path + ".tmp", "w", encoding="utf-8") as file:
    json.dump(source, file, ensure_ascii=False, indent=2)
    file.write("\n")
os.replace(path + ".tmp", path)
PY
cp "$IPA" "$FILE"

echo "==> Done. Upload $FILE to the $TAG release, then commit $SOURCE."
[ -z "$IOS_ONLY" ] || echo "    Create that release with --latest=false: the website and the Mac app follow the latest one."
