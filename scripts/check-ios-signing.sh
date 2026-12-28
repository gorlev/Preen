#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks that the signing code also builds for iOS: compiles zsign, its bridge
# and the bundle patcher for device and simulator and links them with OpenSSL
# into a throwaway library, so a missing symbol fails here.
#
# Usage: scripts/check-ios-signing.sh
# Needs Xcode with the iOS SDK; builds OpenSSL first when needed.
set -euo pipefail

MIN_IOS=17.4
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-openssl-ios.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$ROOT"

SOURCES=(Preen/Vendor/ZsignBridge.mm Preen/Services/BundlePatcher.mm Preen/Services/MachOEditor.cpp)
while IFS= read -r file; do SOURCES+=("$file"); done < <(
    find Preen/Vendor/zsign -name '*.cpp' -o -name '*.c' | sort)

INCLUDES=(-IPreen/Vendor -IPreen/Services)
while IFS= read -r dir; do INCLUDES+=("-I$dir"); done < <(find Preen/Vendor/zsign -type d | sort)

check() {
    local sdk=$1 target=$2
    local openssl="build/openssl-ios/$sdk" objects=() flags object source
    mkdir "$WORK/$sdk"
    for source in "${SOURCES[@]}"; do
        case "$source" in
            *.c) flags=(-std=gnu11) ;;
            *.cpp) flags=(-std=gnu++17 -stdlib=libc++) ;;
            *.mm) flags=(-std=gnu++17 -stdlib=libc++ -fobjc-arc) ;;
        esac
        object="$WORK/$sdk/$(echo "$source" | tr / _).o"
        # zsign and zlib are noisy; only errors matter here.
        xcrun --sdk "$sdk" clang -target "$target" -O1 -w "${flags[@]}" \
            "${INCLUDES[@]}" "-I$openssl/include" -c "$source" -o "$object"
        objects+=("$object")
    done
    xcrun --sdk "$sdk" clang++ -target "$target" -dynamiclib -fobjc-arc -o "$WORK/$sdk/signing.dylib" \
        "${objects[@]}" "$openssl/lib/libssl.a" "$openssl/lib/libcrypto.a" \
        -larchive -framework Foundation -framework CoreGraphics -framework ImageIO
    echo "$sdk: ${#objects[@]} files compiled and linked."
}

check iphoneos "arm64-apple-ios$MIN_IOS"
check iphonesimulator "arm64-apple-ios$MIN_IOS-simulator"
