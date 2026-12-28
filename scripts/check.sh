#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Fast checks that need no device or build:
#   - every .strings, .stringsdict and Info.plist parses (plutil -lint)
#   - no key appears twice in a Localizable.strings
#   - each translation has the same format specifiers (%@, %lld, ...) as its key
#
# With --leaks it instead checks a built app for build machine paths:
#   scripts/check.sh --leaks build/Build/Products/Release/Preen.app
#
# Exits with status 1 when any check fails.
set -uo pipefail
cd "$(dirname "$0")/.."

failures=0
fail() { echo "FAIL  $*"; failures=$((failures + 1)); }
pass() { echo "ok    $*"; }

# MARK: - Built app

check_leaks() {
    local app="$1"
    if [ ! -d "$app" ]; then
        echo "No app bundle at $app"
        exit 2
    fi
    # Home folder paths in any file of the bundle (binaries, plists, resources).
    local hits
    hits=$(grep -rlaF "/Users/" "$app" 2>/dev/null)
    if [ -n "$hits" ]; then
        while IFS= read -r file; do
            fail "build machine path in ${file#"$app"/}"
            grep -aoE "/Users/[^[:cntrl:][:space:]\"']{0,60}" "$file" | sort -u | head -3 | sed 's/^/        /'
        done <<< "$hits"
    else
        pass "no /Users/ paths in $(basename "$app")"
    fi
    # The iPhone app inside is compressed, so its files are checked unpacked.
    local ipa="$app/Contents/Resources/PreenMobile.ipa"
    if [ -f "$ipa" ]; then
        local folder
        folder=$(mktemp -d)
        if unzip -q "$ipa" -d "$folder"; then
            check_leaks "$folder/Payload/Preen.app"
        else
            fail "$(basename "$ipa") cannot be unpacked"
        fi
        rm -rf "$folder"
    fi
}

if [ "${1:-}" = "--leaks" ]; then
    [ $# -eq 2 ] || { echo "Usage: scripts/check.sh --leaks path/to/Preen.app"; exit 2; }
    check_leaks "$2"
    [ "$failures" -eq 0 ] || { echo "$failures check(s) failed."; exit 1; }
    exit 0
fi

# MARK: - Source files

# Tracked and new files, without ignored ones such as build/.
list_files() {
    git ls-files --cached --others --exclude-standard -- "$@" 2>/dev/null \
        | grep -v '/Vendor/' | while IFS= read -r f; do [ -f "$f" ] && echo "$f"; done
}

plists=$(list_files '*.strings' '*.stringsdict' '*Info.plist')
if [ -z "$plists" ]; then
    fail "no localization files or Info.plist found"
fi
while IFS= read -r file; do
    [ -n "$file" ] || continue
    if out=$(plutil -lint "$file" 2>&1); then
        pass "$file parses"
    else
        fail "$out"
    fi
done <<< "$plists"

# The checks below read one `"key" = "value";` entry per line, the format
# of the project's .strings files.
while IFS= read -r file; do
    [ -n "$file" ] || continue

    dupes=$(perl -ne 'print "$1\n" if /^\s*"((?:[^"\\]|\\.)*)"\s*=/' "$file" | LC_ALL=C sort | LC_ALL=C uniq -d)
    if [ -n "$dupes" ]; then
        while IFS= read -r key; do fail "$file: duplicate key \"$key\""; done <<< "$dupes"
    else
        pass "$file has no duplicate keys"
    fi

    # Prints "line: key" for every entry whose value has other specifiers.
    mismatches=$(perl -ne '
        sub specs {
            my $s = shift;
            $s =~ s/%%//g;
            my @found = $s =~ /%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?((?:hh|h|ll|l|q|z|t|j)?[\@dDiuUxXoOfeEgGcCsSp])/g;
            return join(",", sort @found);
        }
        if (/^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;/) {
            print "$.: $1\n" if specs($1) ne specs($2);
        }
    ' "$file") || { fail "$file: could not be read"; continue; }
    if [ -n "$mismatches" ]; then
        while IFS= read -r line; do fail "$file:$line (format specifiers differ)"; done <<< "$mismatches"
    else
        pass "$file format specifiers match"
    fi
done <<< "$(list_files '*Localizable.strings')"

# The website's language pages are generated from site/src.
if out=$(python3 "$(dirname "$0")/build_site.py" --check 2>&1); then
    pass "website pages match site/src"
else
    fail "$out"
fi

if [ "$failures" -eq 0 ]; then
    echo "All checks passed."
else
    echo "$failures check(s) failed."
    exit 1
fi
