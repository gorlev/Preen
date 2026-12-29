<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Preen app icon">
</p>

<h1 align="center">Preen</h1>

<p align="center">
  <strong>Sign and install iOS, iPadOS and tvOS apps from your Mac.</strong><br>
  A native macOS app for sideloading with a free Apple ID or your own developer certificate.
</p>

<p align="center">
  <img alt="Version 0.6.0" src="https://img.shields.io/badge/version-0.6.0-blue">
  <a href="https://github.com/gorlev/Preen/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/gorlev/Preen/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-arm64-555">
  <img alt="License GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-green">
</p>

<p align="center">
  <img alt="Preen on a Mac, an iPad and an iPhone: a source with its apps, and the installed apps with the days each one has left" src="docs/images/devices.png" width="860">
</p>

---

## Contents

- [Features](#features)
- [Two ways to sign](#two-ways-to-sign)
- [Installation](#installation)
- [Quick start](#quick-start)
- [Privacy and security](#privacy-and-security)
- [Troubleshooting](#troubleshooting)
- [Building from source](#building-from-source)
- [Project layout](#project-layout)
- [Contributing](#contributing)
- [Acknowledgements](#acknowledgements)
- [License](#license)

## Features

**Signing**
- **Apple ID signing** — no developer membership needed. Preen registers the device and
  creates the certificate, App ID and provisioning profile for you.
- **Your own certificate** — import a `.p12` and `.mobileprovision` from a developer account.
- **Ad hoc signing** for jailbroken or TrollStore devices, or install an already-signed IPA
  as it is.
- **Install or export** — install straight to a device, or save the signed `.ipa` to a file.

**Advanced options**
- Change the app name, bundle ID, version and icon.
- Allow older system versions, remove iPhone/iPad restrictions, turn on file sharing,
  remove app extensions and the Watch app.
- Use a custom entitlements file and edit any `Info.plist` key.
- Inject `.dylib`, `.framework`, `.bundle` and `.deb` tweaks; the hooking library
  most tweaks need (ElleKit) is added automatically.

**Apps and sources**
- Add Cydia and Sileo repositories and put their free tweaks into an app you have, together
  with the packages they depend on. Paid packages are not supported.
- Browse AltStore-compatible sources with their news, featured apps, screenshots and the
  permissions each app declares.
- Open any `.ipa` from Finder (Open With, the Dock icon or Services > Install with Preen),
  or drag it onto the window.
- Preen reads each app's platform (iOS or tvOS) from the IPA before downloading it and
  only offers matching devices and certificates.
- Downloads are kept in the Library, so reinstalling never downloads the same file twice.
- **Update notifications** when a source publishes a newer version of a Library app, with
  **Update All**, and a way to skip a version or turn updates off for an app.
- Preen checks which system version an app needs and picks the newest one your device runs.
- Sort a source by name, last update or size, and filter it by category.

**Devices**
- iPhone and iPad over USB or Wi-Fi; Apple TV over the network with native pairing
  (no Apple Configurator needed).
- See and remove the apps installed on a device, with Preen's installs marked and the
  free account's 3-app limit shown.
- Install an app on several connected devices in one go.
- **Update without losing data:** with an Apple ID, Preen updates the copy that is on the device
  even if it was signed another way, as long as it belongs to the same developer team.
- **Back up and restore an app's data** (development-signed apps; Keychain items are not
  included), also when an existing copy has to be removed first.
- **Open with JIT** — start a development-signed app with just-in-time compilation
  allowed (emulators and similar apps need it). Requires iOS, iPadOS or tvOS 17.4 or later,
  Developer Mode and Xcode on the Mac, whose Developer Disk Image Preen mounts when
  needed. On A15, M2 and later chips with iOS 26 or later, the app itself has to support
  JIT there; Preen serves the requests of apps that do.
- A live **device log** window with filtering and saving.

**Staying signed**
- **Automatic refresh** renews installs before their signature expires — fully automatic
  with an Apple ID, and with a newer certificate or profile otherwise. Your tweaks, icon and
  other options are kept.
- **Lives in the menu bar:** waiting updates, running jobs and upcoming refreshes are one click
  away, without a Dock icon while no window is open; it can open at login.
- A desktop **widget** shows the next refreshes and available updates.
- Jobs run one after another in a queue you can stop at any time.

**On the iPhone, without the Mac**
- Preen can install a small **Preen for iPhone** from the device's page, by cable or over Wi-Fi.
  It shows how long each app still opens, renews apps over Wi-Fi and reminds you before one
  stops.
- Install apps there from your sources, a link or an `.ipa` in Files, and update one app or all
  of them when a source has a new version. You can also skip a version, turn updates off or go
  back to an older version.
- Change an app's name, icon and other signing options before it is installed.
- It also runs on the iPad with a layout of its own. This is experimental: it has not been
  tried on a real iPad yet.
- A `preen://source?url=…` link on a web page adds a source there and on the Mac.
- It signs with a free or paid Apple ID or your own certificate. On the same network, both
  apps keep each other up to date; you can also send your certificates from the Mac.
- It updates itself without the Mac, and accepts a new version only with Preen's signature.
- Renew every app from a reminder, from the menu of Preen's icon or with a **Shortcuts** action.
- Renewing and installing need Wi-Fi and do not work over mobile data. With a free account,
  Preen for iPhone takes one of the three app places and has to be renewed every 7 days too.
  Requires iOS 17.4 or later.
- Without a Mac, you need a computer only once, for the setup: install it with AltStore, SideStore
  or a similar tool. It then asks for a pairing file of the phone (the lockdown kind), which you
  can make on any computer, for example with [idevice_pair](https://github.com/jkcoxson/idevice_pair).
  After that it renews your apps on the phone over Wi-Fi, without a computer or a VPN.

**A real Mac app**
- Native SwiftUI, light and dark appearance, menu commands with keyboard shortcuts,
  in English, Turkish, German, Spanish and French.
- **Shortcuts** actions to install an IPA, check for updates, refresh expiring apps and
  list your Library.
- Updates itself (Sparkle, with signed updates), **encrypted backup and restore** of your
  sources, certificates and settings, and a privacy-safe diagnostics report for bug reports.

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

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for localization rules and the screenshot
mode, and [docs/RELEASING.md](docs/RELEASING.md) for the release checklist.

## Project layout

```
Preen/
  App/         App entry point and scenes
  Views/       SwiftUI views: one file per page, sheets, Settings, Signing Guide
  Services/    Sources, downloads, signing, auto-refresh, Apple ID, device access
  Intents/     Shortcuts actions (App Intents)
  Models/      Plain data types
  Resources/   App icon (Icon Composer), localizations, Info.plist
  Vendor/      zsign (code signing), ElleKit (tweaks) and preen-idevice (Rust: devices, Apple ID)
PreenMobile/   Preen for iPhone; shares models and device code with the Mac app
docs/          Design notes, development and release guides, screenshots
scripts/       Disk image, iPhone app and check scripts
```

## Contributing

Bug reports and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md)
first, and report security issues privately as described in [SECURITY.md](SECURITY.md).
Changes are recorded in [CHANGELOG.md](CHANGELOG.md).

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
