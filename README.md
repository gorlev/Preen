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
- **Native Apple TV pairing** — discover an Apple TV from its Remote App and Devices
  screen, start pairing so tvOS displays a PIN, then enter it and reconnect without
  Apple Configurator.
- **Library** — track what you've downloaded, signed and installed.
- Clean, native SwiftUI interface.

## Requirements

- macOS 14 (Sonoma) or later — **Apple Silicon** (the native dependencies are
  built for arm64; released builds are Apple Silicon only)
- Xcode 15 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- OpenSSL 3 (`brew install openssl@3`) — the bundled zsign signer links against it
  statically. Build settings expect the Homebrew prefix `/opt/homebrew/opt/openssl@3`
  (Apple Silicon).
- Rust toolchain (`brew install rust`) — the device backend (`Preen/Vendor/preen-idevice`)
  is a Rust staticlib built by a pre-build script via `cargo`.

## Building

The Xcode project is generated from `project.yml`, so it is not checked in:

```sh
xcodegen generate
xcodebuild -project Preen.xcodeproj -scheme Preen build
# or open it in Xcode:
open Preen.xcodeproj
```

## Usage notes

- **First launch:** the app is not notarized, so right-click it in Finder and choose
  *Open* the first time to get past Gatekeeper.
- **Signing material:** import an Apple **Development** `.p12` together with a
  `.mobileprovision` whose device list includes the UDID of the device you are
  installing onto. Free 7-day certificates work but must be re-signed weekly — the
  Library shows a reminder before they expire.
- **Platform match:** iOS apps install on iPhone/iPad, tvOS apps on Apple TV. Installing
  an iOS app onto an Apple TV is rejected up front (this is the usual cause of
  "application verification failed").
- **Wi-Fi:** to reach an iPhone/iPad over the network, connect it via USB once and choose
  *Enable Wi-Fi connection* from its row; it then stays visible on the same network.
- **Apple TV:** put the Mac and Apple TV on the same local network, open *Settings →
  Remotes and Devices → Remote App and Devices* on the Apple TV, then use *Add Device*
  in Preen to discover it. Start pairing, then enter the six-digit PIN that appears.

## Status

Working: AltStore source browsing, IPA download, local IPA import, certificate
import/parsing, real code signing (zsign), usbmuxd device detection, and native
Apple TV RemotePairing discovery/PIN exchange. Device installation uses AFC and
installation_proxy over USB or an authenticated Apple TV RemotePairing tunnel.

## Third-party

- [zsign](https://github.com/zhlynn/zsign) (MIT) — vendored under `Preen/Vendor/zsign`
  and used for code signing. Its license is kept alongside the sources.
- [idevice](https://github.com/jkcoxson/idevice) — wrapped by the Rust crate under
  `Preen/Vendor/preen-idevice` for device communication (usbmuxd, lockdown, AFC,
  installation_proxy).

## License

Preen is licensed under the GNU General Public License v3.0. See [LICENSE](LICENSE).
