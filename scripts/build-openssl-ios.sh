#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds static OpenSSL libraries for iOS from the official source release and
# writes them to build/openssl-ios/{iphoneos,iphonesimulator}/{lib,include}.
# The signing code of the iOS app links them; the Mac app uses Homebrew's
# OpenSSL of the same version. Does nothing when they are already built.
#
# Usage: scripts/build-openssl-ios.sh
# Needs Xcode with the iOS SDK.
set -euo pipefail

VERSION=3.6.4
# From openssl-$VERSION.tar.gz.sha256 of the same release.
SHA256=9bffaa1ad1e07b354c21bd3324ec02fa15579f45a7d0494b3e74bc449b7333ef
URL="https://github.com/openssl/openssl/releases/download/openssl-$VERSION/openssl-$VERSION.tar.gz"
MIN_IOS=17.4
# A path that exists on no device, so no configuration file is read from it.
PREFIX=/usr/local/openssl-ios

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/openssl-ios"
STAMP="$VERSION iOS$MIN_IOS"

built() {
    local dir="$OUT/$1"
    [ -f "$dir/lib/libcrypto.a" ] && [ -f "$dir/lib/libssl.a" ] &&
        [ -f "$dir/include/openssl/opensslv.h" ] &&
        [ "$(cat "$dir/version" 2>/dev/null)" = "$STAMP" ]
}

if built iphoneos && built iphonesimulator; then
    echo "OpenSSL $VERSION for iOS is already built."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir "$WORK/download"
curl -fsSL -o "$WORK/download/openssl.tar.gz" "$URL"
echo "$SHA256  $WORK/download/openssl.tar.gz" | shasum -a 256 -c - >/dev/null

JOBS=$(( ($(sysctl -n hw.ncpu) + 1) / 2 ))

# Builds one platform in its own copy of the source. Sources are compiled by
# relative path, so no path of this machine ends up in the libraries (a
# -ffile-prefix-map flag would itself be recorded in the version information).
build() {
    local sdk=$1 target=$2 min_flag=$3
    local src="$WORK/src-$sdk" stage="$WORK/stage-$sdk"
    mkdir "$src"
    tar -xzf "$WORK/download/openssl.tar.gz" -C "$src" --strip-components 1
    cd "$src"
    # no-module builds the legacy provider (old .p12 files) into libcrypto.
    ./Configure "$target" no-shared no-module no-tests no-apps no-docs no-engine no-dso \
        --prefix="$PREFIX" --openssldir="$PREFIX/ssl" --libdir=lib "$min_flag"
    make -j"$JOBS" build_libs
    make install_dev DESTDIR="$stage"
}

build iphoneos ios64-xcrun "-mios-version-min=$MIN_IOS" >"$WORK/iphoneos.log" 2>&1 &
DEVICE_PID=$!
build iphonesimulator iossimulator-arm64-xcrun "-mios-simulator-version-min=$MIN_IOS" \
    >"$WORK/iphonesimulator.log" 2>&1 &
SIMULATOR_PID=$!

FAILED=0
wait "$DEVICE_PID" || { tail -40 "$WORK/iphoneos.log"; FAILED=1; }
wait "$SIMULATOR_PID" || { tail -40 "$WORK/iphonesimulator.log"; FAILED=1; }
[ "$FAILED" = 0 ] || exit 1

for sdk in iphoneos iphonesimulator; do
    built_dir="$WORK/stage-$sdk$PREFIX"
    for lib in libcrypto.a libssl.a; do
        if strings -a "$built_dir/lib/$lib" | grep -qF -e "/Users/" -e "$HOME" -e "$WORK" -e "$(id -un)"; then
            echo "$lib for $sdk contains a path or user name of this machine."
            exit 1
        fi
    done
    rm -rf "${OUT:?}/$sdk"
    mkdir -p "$OUT/$sdk/lib"
    cp "$built_dir/lib/libcrypto.a" "$built_dir/lib/libssl.a" "$OUT/$sdk/lib/"
    cp -R "$built_dir/include" "$OUT/$sdk/include"
    echo "$STAMP" > "$OUT/$sdk/version"
done
echo "Wrote OpenSSL $VERSION for iOS to build/openssl-ios"
