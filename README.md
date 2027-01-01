<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Preen app icon">
</p>

<h1 align="center">Preen</h1>

<p align="center">
  <strong>Sign and install iOS, iPadOS and tvOS apps from your Mac.</strong><br>
  A native macOS app for sideloading with a free Apple ID or your own developer certificate.
</p>

<p align="center">
  <img alt="Version 0.6.1" src="https://img.shields.io/badge/version-0.6.1-blue">
  <a href="https://github.com/gorlev/Preen/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/gorlev/Preen/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-arm64-555">
  <img alt="License GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-green">
</p>

<p align="center">
  <img alt="Preen on a Mac, an iPad and an iPhone: a source with its apps, and the installed apps with the days each one has left" src="docs/images/devices.png" width="860">
</p>

---

## Features

**Sign and install**
- With a free or paid **Apple ID**: Preen registers the device and creates the certificate,
  App ID and profile for you. Or with **your own certificate** (`.p12` and `.mobileprovision`).
- Apps with a VPN need a paid Apple Developer account. With one, Preen turns on Network
  Extensions for them.
- With a paid account, an app can also be **signed for notifications**: Preen makes the
  distribution certificate and Ad Hoc profile that push notifications need.
- Install straight to a device, to several at once, or save the signed `.ipa`. Ad hoc signing
  covers jailbroken and TrollStore devices.
- Change an app's name, icon, bundle ID, version, entitlements and `Info.plist`, and add tweaks
  (`.deb`, `.dylib`, `.framework`, `.bundle`).

**Find apps**
- Browse AltStore-compatible sources, and Cydia and Sileo repositories for free tweaks.
- Open or drop any `.ipa`. Preen offers only the devices and versions that fit the app.
- Get notified about new versions, update everything at once, or skip a version.

**Keep them working**
- Preen renews installs before their signature expires, from the menu bar if you like.
- With an Apple ID, updates keep an app's data. You can also back it up and restore it
  (development-signed apps, without Keychain items).
- See and remove what is installed, open apps with **JIT**, and read a live **device log**.

**On the iPhone and iPad**
- Install **Preen for iPhone** from the device's page. It renews, installs and updates apps over
  Wi-Fi without the Mac, and reminds you before one stops opening.
- It can also install and renew tvOS apps on an **Apple TV** on the same Wi-Fi, after pairing with
  a code.
- It works with the same Apple ID or certificate, stays in step with the Mac and updates itself.
- It needs iOS 17.4 or later and Wi-Fi. Without Wi-Fi it can still install or update a single app
  that is signed with your own certificate or a paid Apple ID. With a free account it takes one
  of the three app places. The iPad layout is experimental: no real iPad has tried it yet.

**A real Mac app**
- Native SwiftUI in English, Turkish, German, Spanish and French, with a widget, Shortcuts
  actions, encrypted backups of your setup and signed updates.

[CHANGELOG.md](CHANGELOG.md) describes every feature in detail.

## Two ways to sign

| | Apple ID | Own certificate |
|---|---|---|
| **For** | Anyone with an Apple ID | Apple Developer Program members |
| **You provide** | Apple ID, password and a two-factor code | A `.p12` and a `.mobileprovision` |
| **Preen does** | Registers the device, creates the certificate, App ID and profile | Uses your files as they are |
| **Valid for** | 7 days with a free account (renewed automatically), 1 year with a paid one | Your profile's expiry |
| **Limits** | Free accounts: 3 apps per device, 10 new App IDs per 7 days | Your account's limits |

<p align="center">
  <img alt="The Signing page with a signed-in Apple ID and imported certificates" src="docs/images/signing.png" width="760">
</p>

## Installation

1. Download the latest `Preen-x.y.z.dmg` from the [Releases](../../releases) page.
2. Open the disk image and drag **Preen** to **Applications**.
3. Preen is not notarized. The first time, open it once, then go to
   **System Settings → Privacy & Security** and click **Open Anyway**.

Released builds run on Apple Silicon Macs with macOS 14 or later.

**Without a Mac**, a computer is needed once: install `Preen-iOS-x.y.z.ipa` with AltStore,
SideStore or a similar tool, then give Preen a lockdown pairing file of the phone, for example
from [idevice_pair](https://github.com/jkcoxson/idevice_pair).

## Quick start

1. **Set up signing.** Open **Signing** in the sidebar and choose
   **Sign In with Apple ID…**, or import your certificate with **Import Certificate…**.
2. **Connect a device.** Plug in an iPhone or iPad and tap **Trust**, or pair an Apple TV
   with **Add Device…** (File menu).
3. **Turn on Developer Mode** on iPhone or iPad (iOS 16 and later):
   **Settings → Privacy & Security → Developer Mode**, then restart. Apple TV does not
   need this.
4. **Install an app.** Pick an app from a source or drop an `.ipa` onto the window, then
   choose **Sign and Install…**.

The built-in **Signing Guide** (Help menu) explains every step, including how to get a
certificate with Xcode or the developer portal.

## Privacy and security

- **Your Apple ID password is sent only to Apple.** After Apple accepts it, Preen keeps it
  in the macOS Keychain (this Mac only) so weekly renewals can run unattended. Signing out
  removes it.
- **Anisette.** Apple's sign-in needs device verification data ("anisette"). When the Mac
  cannot produce it itself — macOS 27 and later — Preen fetches it from a remote anisette
  server. The server sees your IP address and a random device identifier, never your
  Apple ID, password, codes or session. You can choose the server in
  **Settings → General**.
- **Certificates** you import are stored in Preen's Application Support folder; their
  passwords live in the Keychain.
- **Preen for iPhone** gets your Apple ID session, its signing certificate, the pairing record
  and the list of installs from the Mac, never the password. Your own certificates are sent only
  when you choose it, together with their private keys and passwords.
- **Installing on the iPhone without Wi-Fi** goes through iOS's web install, which needs a small
  file from `install.getpreen.app`. That service receives the app's name, bundle ID and version
  and stores nothing; the app itself never leaves the phone. Its code is in `server/manifest`.
- Preen has no analytics, no telemetry and no accounts of its own.

## Troubleshooting

| Problem | What to do |
|---|---|
| The app opens on the device and closes at once | Turn on Developer Mode (iOS 16+). With a free account, the signature may have expired: refresh it in the Library. |
| "This profile does not contain the device's UDID" | Register the device in your developer account and download the profile again, or use Apple ID signing, which registers it for you. |
| "Maximum number of installed apps" | Free accounts can run 3 sideloaded apps per device at a time. Remove one first. |
| "App ID limit reached" | Free accounts can create 10 App IDs per 7 days. Wait, or reinstall an app you signed before. |
| An Apple TV is not found | Keep **Settings → Remotes and Devices → Remote App and Devices** open on the Apple TV, use the same network, and turn off VPN or iCloud Private Relay. |
| "JIT could not be enabled" | The app must be signed with an Apple ID or a development certificate, the device unlocked with Developer Mode on, and Xcode installed and opened once on the Mac. On an iPhone 13 or later with iOS 26 or later, only apps built for JIT on those systems can use it. |
| Sign-in fails with an anisette error | Try again later or pick another anisette server in Settings. |

For anything else, open **Window → Device Log** while installing — the reason is usually there.

## Building from source

**Requirements**
- macOS 14 or later on Apple Silicon, Xcode 15 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- OpenSSL 3: `brew install openssl@3` (linked statically; expected at `/opt/homebrew/opt/openssl@3`)
- Rust: `brew install rust` (the device and Apple ID backend is a Rust static library built
  by a pre-build script)

**Build**

```sh
xcodegen generate
xcodebuild -project Preen.xcodeproj -scheme Preen build
```

Or open `Preen.xcodeproj` in Xcode. The Xcode project is generated from `project.yml` and
is not checked in. To build a disk image, run `scripts/build-dmg.sh`.

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for the project layout, localization
rules and the screenshot mode, and [docs/RELEASING.md](docs/RELEASING.md) for the release checklist.

## Contributing

Bug reports and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md)
first, and report security issues privately as described in [SECURITY.md](SECURITY.md).

## Acknowledgements

Preen builds on these open-source projects:

- [zsign](https://github.com/zhlynn/zsign) (MIT) — code signing, vendored under `Preen/Vendor/zsign`.
- [ElleKit](https://github.com/tealbathingsuit/ellekit) (BSD-3-Clause) — hooking library
  added to apps with tweaks, under `Preen/Vendor/ElleKit`.
- [idevice](https://github.com/jkcoxson/idevice) (MIT) — usbmuxd, lockdown, AFC, installation
  proxy, syslog relay and RemotePairing.
- [isideload](https://github.com/nab138/isideload) (MIT) — Apple ID sign-in, anisette and
  Apple's developer services.
- [Sparkle](https://sparkle-project.org) (MIT) — updates of Preen itself, as a Swift package.

## License

Preen is free software, licensed under the [GNU General Public License v3.0](LICENSE).

Preen is not affiliated with or endorsed by Apple Inc. Apple, iPhone, iPad, Apple TV,
macOS, iOS, iPadOS and tvOS are trademarks of Apple Inc. Only install apps you have the
right to use.
