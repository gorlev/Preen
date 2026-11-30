# Preen

A native macOS app for sideloading iOS, iPadOS and tvOS apps from your Mac using
your own signing certificates — with first-class support for AltStore-compatible
sources.

Preen re-signs an `.ipa` with a signing identity you provide (a `.p12` key/cert
pair plus a `.mobileprovision` profile) and installs it onto a connected device
over USB (iPhone/iPad) or wirelessly (Apple TV).

## Features

- **AltStore sources** — add AltStore-compatible JSON repositories and browse their apps.
- **Two ways to sign** — sign in with an **Apple ID** (no developer membership needed:
  Preen registers the device and creates the certificate, App ID and profile, and renews a
  free account's 7-day signature automatically), or import your own `.p12` +
  `.mobileprovision` from a developer account.
- **Sign & install** — pick a version, a certificate and a target device in one sheet.
- **Signing modes** — sign with a certificate, sign ad hoc (for jailbroken or TrollStore
  devices) or install an already-signed IPA as is; install on a device or save the
  signed IPA to a file.
- **Advanced options** — change the app name, bundle ID, version and icon; allow older
  system versions, remove iPhone/iPad restrictions, turn on file sharing, remove
  extensions; use a custom entitlements file; inject .dylib, .framework, .bundle or .deb
  tweaks; set or remove any Info.plist key.
- **Queue** — jobs run one after another and can be stopped from the Activity popover.
- **Automatic refresh** — Preen remembers what it installed on each device and, before a
  signature expires, signs and installs the app again with a newer certificate or profile
  (for a free account: the profile Xcode renews every week). A menu bar icon keeps it
  running in the background, and it can open at login.
- **Device log** — a live log window for connected iPhones, iPads and Apple TVs, with a
  filter and saving to a file.
- **Three-column window** — a sidebar with Library, per-source pages, Certificates and
  Devices; drag an `.ipa` onto the window to import it.
- **Menu commands with shortcuts** — ⌘N add source, ⌘O import IPA, ⇧⌘O import
  certificate, ⌘R refresh, ⌘1–⌘4 switch pages.
- **Device manager** — see connected iPhone/iPad (USB) and Apple TV (wireless) devices.
- **Native Apple TV pairing** — discover an Apple TV from its Remote App and Devices
  screen, start pairing so tvOS displays a PIN, then enter it and reconnect without
  Apple Configurator.
- **Library** — track what you've downloaded, signed and installed.
- **Signing Guide** — a built-in window (Help → Signing Guide) that walks through getting
  a certificate and profile with Xcode or the developer portal.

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

- **Apple ID signing:** the password is sent only to Apple and kept in the macOS Keychain
  so weekly renewals can run unattended. Sign-in needs anisette data; when the Mac cannot
  produce it (macOS 27 and later), Preen fetches it from a remote anisette server, which
  sees your IP address but never your Apple ID, password or codes. The server can be
  changed in Settings. Free accounts are limited by Apple to 3 apps per device and 10 App
  IDs per 7 days, and the app's bundle ID gets the team ID appended.

- **First launch:** the app is not notarized. Open Preen once, then go to *System Settings →
  Privacy & Security*, click *Open Anyway* and confirm. (Right-click → Open no longer
  bypasses Gatekeeper on macOS 15 and later.)
- **Signing material:** import an Apple Development or Apple Distribution `.p12` together
  with a Development or Ad Hoc `.mobileprovision` whose device list includes the UDID of
  the device you are installing onto. With a free Apple ID, the certificate and profile
  come from Xcode; the profile expires after 7 days (max 3 apps per device, 10 App IDs per
  week). If the profile uses an explicit (non-wildcard) App ID, set *Advanced Options →
  Bundle identifier* to match it. *Help → Signing Guide* covers both routes.
- **Developer Mode:** on iOS/iPadOS 16 and later, enable *Settings → Privacy & Security →
  Developer Mode* to run development-signed apps. It is not needed on Apple TV.
- **Platform match:** iOS apps install on iPhone/iPad, tvOS apps on Apple TV. Installing
  an iOS app onto an Apple TV is rejected up front (one common cause of install failures).
- **Wi-Fi:** to reach an iPhone/iPad over the network, connect it via USB once and choose
  *Enable Wi-Fi Connection* from its page. This is the same setting as Finder's *Show this
  iPhone when on Wi-Fi*; the device must stay awake on the same network.
- **Apple TV:** put the Mac and Apple TV on the same local network, open *Settings →
  Remotes and Devices → Remote App and Devices* on the Apple TV, then use *Add Device…*
  in Preen to discover it. Start pairing, then enter the six-digit PIN that appears.
  A VPN or iCloud Private Relay can block discovery.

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
- [isideload](https://github.com/nab138/isideload) (MIT) — used by the same crate for
  Apple ID sign-in, anisette and Apple's developer services.

## License

Preen is licensed under the GNU General Public License v3.0. See [LICENSE](LICENSE).
