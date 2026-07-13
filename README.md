# Preen

A native macOS app for sideloading iOS, iPadOS and tvOS apps from your Mac using
your own signing certificates — with first-class support for AltStore-compatible
sources.

Preen re-signs an `.ipa` with a signing identity you provide (a `.p12` key/cert
pair plus a `.mobileprovision` profile) and installs it onto a connected device
over USB (iPhone/iPad) or wirelessly (Apple TV).

## Features

- **AltStore sources** — add AltStore-compatible JSON repositories and browse their apps.
- **Bring your own certificate** — import your `.p12` + `.mobileprovision`; no account required.
- **Sign & install** — pick a version, a certificate and a target device in one sheet.
- **Device manager** — see connected iPhone/iPad (USB) and Apple TV (wireless) devices.
- **Library** — track what you've downloaded, signed and installed.
- Clean, native SwiftUI interface.

## Requirements

- macOS 14 (Sonoma) or later
- Xcode 15 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- OpenSSL 3 (`brew install openssl@3`) — the bundled zsign signer links against it
  statically. Build settings expect the Homebrew prefix `/opt/homebrew/opt/openssl@3`
  (Apple Silicon).

## Building

The Xcode project is generated from `project.yml`, so it is not checked in:

```sh
xcodegen generate
xcodebuild -project Preen.xcodeproj -scheme Preen build
# or open it in Xcode:
open Preen.xcodeproj
```

## Status

Early development. The UI shell and app model are in place; source parsing,
certificate handling, signing (zsign) and device installation (idevice) are
landing incrementally.

## Third-party

- [zsign](https://github.com/zhlynn/zsign) (MIT) — vendored under `Preen/Vendor/zsign`
  and used for code signing. Its license is kept alongside the sources.

## License

Preen is licensed under the GNU General Public License v3.0. See [LICENSE](LICENSE).
