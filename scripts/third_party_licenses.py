#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Writes Preen/Resources/ThirdPartyLicenses.txt: the licenses of everything
built into Preen.app (Sparkle, OpenSSL, zsign, zlib, MiniZip, ElleKit and the
Rust crates of the device library). MIT, BSD and Apache licenses require their
text to travel with the app, so the file is bundled and shown in Settings.

Usage:
  scripts/third_party_licenses.py [--sparkle DIR] [--openssl DIR] [--check]

--sparkle  Sparkle's package checkout (found automatically in build/ or
           Xcode's DerivedData after a build).
--openssl  The OpenSSL prefix the app links against
           (default /opt/homebrew/opt/openssl@3).
--check    Do not write; exit 1 if the committed file is out of date.
"""

import argparse
import glob
import json
import os
import plistlib
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CRATE = os.path.join(ROOT, "Preen", "Vendor", "preen-idevice")
ZSIGN = os.path.join(ROOT, "Preen", "Vendor", "zsign")
ELLEKIT = os.path.join(ROOT, "Preen", "Vendor", "ElleKit")
OUTPUT = os.path.join(ROOT, "Preen", "Resources", "ThirdPartyLicenses.txt")
TEMPLATES = os.path.join(ROOT, "scripts", "licenses")
# The Mac app and Preen on the iPhone share one list.
TARGETS = ["aarch64-apple-darwin", "aarch64-apple-ios"]
LICENSE_NAME = re.compile(r"^(licen[cs]e|copying|notice|unlicense)", re.IGNORECASE)
RULE = "=" * 78


def fail(message):
    sys.exit(f"third_party_licenses: {message}")


def read(path):
    with open(path, encoding="utf-8", errors="replace") as handle:
        return handle.read().replace("\r\n", "\n").strip()


def header_notice(path, start, end):
    """The license block at the top of a C header, without the comment marks."""
    text = read(path)
    begin = text.index(start)
    finish = text.index(end, begin) + len(end)
    lines = [line.strip() for line in text[begin:finish].splitlines()]
    return "\n".join(lines)


def find_sparkle(explicit):
    candidates = [explicit] if explicit else []
    candidates.append(os.path.join(ROOT, "build", "SourcePackages", "checkouts", "Sparkle"))
    candidates += sorted(glob.glob(os.path.expanduser(
        "~/Library/Developer/Xcode/DerivedData/*/SourcePackages/checkouts/Sparkle")))
    for path in candidates:
        if path and os.path.isfile(os.path.join(path, "LICENSE")):
            return path
    fail("Sparkle's checkout was not found; build the app once or pass --sparkle DIR")


def sparkle_version():
    with open(os.path.join(ROOT, "project.yml"), encoding="utf-8") as handle:
        match = re.search(r"Sparkle:\s*\n\s*url:.*\n\s*exactVersion:\s*\"?([\d.]+)", handle.read())
    return match.group(1) if match else ""


def openssl_section(prefix):
    path = os.path.join(prefix, "LICENSE.txt")
    if not os.path.isfile(path):
        fail(f"OpenSSL license not found in {prefix}; pass --openssl DIR")
    # Homebrew's opt/ link points into Cellar/openssl@3/<version>.
    version = os.path.basename(os.path.realpath(prefix))
    name = f"OpenSSL {version}" if re.match(r"^\d", version) else "OpenSSL"
    return name, "https://www.openssl.org", read(path)


def rust_crates():
    """Packages linked into the device library: normal dependencies only, for
    the apps' targets. Build scripts and test-only crates are not shipped."""
    packages = {}
    for target in TARGETS:
        packages.update((p["id"], p) for p in crates_for(target))
    return sorted(packages.values(), key=lambda p: (p["name"], p["version"]))


def crates_for(target):
    output = subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", target],
        cwd=CRATE, capture_output=True, text=True)
    if output.returncode != 0:
        fail("cargo metadata failed:\n" + output.stderr)
    meta = json.loads(output.stdout)
    packages = {p["id"]: p for p in meta["packages"]}
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    root = meta["resolve"]["root"]
    shipped, queue = set(), [root]
    while queue:
        current = queue.pop()
        for dep in nodes[current]["deps"]:
            normal = any(kind["kind"] is None for kind in dep["dep_kinds"])
            if normal and dep["pkg"] not in shipped:
                shipped.add(dep["pkg"])
                queue.append(dep["pkg"])
    return [packages[p] for p in shipped]


def crate_texts(package):
    folder = os.path.dirname(package["manifest_path"])
    names = sorted(n for n in os.listdir(folder)
                   if LICENSE_NAME.match(n) and os.path.isfile(os.path.join(folder, n)))
    if not names and package.get("license_file"):
        names = [package["license_file"]]
    return [read(os.path.join(folder, name)) for name in names]


def standard_text(package):
    """For a crate published without a license file: the standard text of the
    license it declares, with its authors as the copyright holders. Where a
    crate offers MIT or Apache, MIT is used (the shorter one)."""
    spdx = package.get("license") or ""
    holders = ", ".join(re.sub(r"\s*<[^>]*>", "", a) for a in package.get("authors") or [])
    holders = holders or f"the {package['name']} authors"
    if "MIT" in spdx:
        return read(os.path.join(TEMPLATES, "MIT.txt")).replace("{copyright}", holders)
    source = package.get("repository") or package["name"]
    if "Apache-2.0" in spdx:
        return f"Copyright the {package['name']} authors ({source})\n\n" + read(
            os.path.join(TEMPLATES, "Apache-2.0.txt"))
    if "LGPL-2.1" in spdx:
        return f"Copyright the {package['name']} authors ({source})\n\n" + read(
            os.path.join(TEMPLATES, "LGPL-2.1.txt"))
    if "MPL-2.0" in spdx:
        # MPL section 3.2: say where the source code can be obtained.
        return f"Copyright the {package['name']} authors. Source code: {source}\n\n" + read(
            os.path.join(TEMPLATES, "MPL-2.0.txt"))
    fail(f"{package['name']} ships no license file and declares {spdx or 'no license'}")


def normalized(text):
    return re.sub(r"\s+", " ", text).strip()


def generate(args):
    sparkle = find_sparkle(args.sparkle)
    parts = [
        "Third-party software in Preen",
        "",
        "Preen is free software under the GNU General Public License, version 3 or",
        "later. It includes the following software by other authors, each under its",
        "own license, reproduced below as those licenses require.",
    ]

    def section(title, url, text):
        parts.extend(["", RULE, title, url, RULE, "", text])

    section(f"Sparkle {sparkle_version()}".strip(), "https://sparkle-project.org",
            read(os.path.join(sparkle, "LICENSE")))
    section(*openssl_section(args.openssl))
    section("zsign", "https://github.com/zhlynn/zsign", read(os.path.join(ZSIGN, "LICENSE")))
    section("zlib 1.3.1", "https://zlib.net",
            header_notice(os.path.join(ZSIGN, "third-party", "zlib", "zlib.h"),
                          "Copyright (C) 1995", "madler@alumni.caltech.edu"))
    section("MiniZip 1.1", "http://www.winimage.com/zLibDll/minizip.html",
            header_notice(os.path.join(ZSIGN, "third-party", "minizip", "unzip.h"),
                          "Copyright (C) 1998", "altered from any source distribution."))
    with open(os.path.join(ELLEKIT, "Info.plist"), "rb") as handle:
        ellekit_version = plistlib.load(handle)["CFBundleShortVersionString"]
    section(f"ElleKit {ellekit_version}", "https://github.com/tealbathingsuit/ellekit",
            read(os.path.join(ELLEKIT, "LICENSE")))

    # Crates that ship the same license text are listed together, so the
    # common Apache and MIT texts appear once instead of hundreds of times.
    groups, order = {}, []
    for package in rust_crates():
        label = f"{package['name']} {package['version']}"
        for text in crate_texts(package) or [standard_text(package)]:
            key = normalized(text)
            if key not in groups:
                groups[key] = (text, [])
                order.append(key)
            if label not in groups[key][1]:
                groups[key][1].append(label)

    parts.extend(["", RULE, "Rust crates (device communication and Apple ID sign-in)", RULE])
    for key in order:
        text, labels = groups[key]
        parts.extend(["", "Used by: " + ", ".join(labels), "-" * 78, "", text])

    result = "\n".join(parts) + "\n"
    # The file is published inside the app: it must not name this machine.
    if "/Users/" in result or os.path.expanduser("~") in result:
        fail("generated text contains a local path")
    return result


def comparable(text):
    # OpenSSL's license is the same for every 3.x release; a build machine
    # with another patch version must not make the check fail.
    return re.sub(r"^OpenSSL [\d.]+$", "OpenSSL", text, flags=re.MULTILINE)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--sparkle")
    parser.add_argument("--openssl", default="/opt/homebrew/opt/openssl@3")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    text = generate(args)
    if args.check:
        current = read(OUTPUT) + "\n" if os.path.exists(OUTPUT) else ""
        if comparable(current) != comparable(text):
            fail("ThirdPartyLicenses.txt is out of date; run scripts/third_party_licenses.py")
        print("ok    ThirdPartyLicenses.txt is up to date")
        return
    with open(OUTPUT, "w", encoding="utf-8") as handle:
        handle.write(text)
    print(f"wrote {os.path.relpath(OUTPUT, ROOT)} ({len(text) // 1024} KB)")


if __name__ == "__main__":
    main()
