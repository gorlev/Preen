# Development notes

## Layout

- `Preen/Services`, `Preen/Models`: sources, downloads, certificates, signing
  (`Vendor/ZsignBridge.mm`) and the device backend (`DeviceService.swift`, which
  calls the Rust crate in `Vendor/preen-idevice`).
- `Preen/Views`: the main window (`RootView.swift`, `Navigation.swift`), one file
  per sidebar page (list + detail), the sheets, Settings and the Signing Guide.
  The design rules the views follow are in [DESIGN.md](DESIGN.md).
- `Preen/Intents`: Shortcuts actions. They run inside the app process and use
  the same model as the windows (`AppModel.shared`). Ready-made shortcut phrases
  are Turkish in `PreenShortcuts.swift` and English in
  `en.lproj/AppShortcuts.strings`; action titles and messages go through
  `Localizable.strings` like every other string.
- `Services/AppUpdater.swift`: updates of Preen itself through Sparkle, the only
  Swift package dependency (pinned in `project.yml`; Xcode fetches it on the first
  build). Not to be confused with `UpdateChecker.swift`, which finds new versions of
  Library apps in sources. Snapshot mode never starts the updater. Releasing an
  update is described in [RELEASING.md](RELEASING.md).

## Library entries and installs

An `InstallRecord` points to its Library app by id, so an entry keeps its id when its file is
replaced. `Services/InstallHistory.swift` holds these rules as plain functions: replacing an
entry, connecting records that lost theirs, keeping the old `.ipa` for a device that cannot run
the new version, and the options the next install starts with. Change the Library through
`upsertLibraryApp`, never by inserting an app.

Files next to the Library in `~/Library/Application Support/Preen`:

- `SigningFiles/<content hash>/<name>`: copies of tweaks, icons and entitlements that installs
  use (`SigningFileStore.swift`). Unused ones are deleted at launch.
- `AppData/<id>/`: app data backups (`AppDataStore.swift`); `data/` is written by the Rust
  crate (`appdata.rs`), `backup.json` last. They are not encrypted and not part of a
  `.preenbackup`.

## Running without a window

`App/PreenAppDelegate.swift` starts the background work (`AppModel.start()`), so nothing may
depend on the main window being open. `App/MenuBarController.swift` owns the menu bar icon and
its panel (`Views/MenuBarPanel.swift`), `App/DockPresence.swift` switches the Dock icon, and
`Services/Notifier.swift` is the only place that posts notifications. Debug builds behave as
if macOS had opened them at login when `PREEN_LOGIN_LAUNCH=1` is set.

## Widget

`PreenWidget/` is a WidgetKit extension embedded in `Contents/PlugIns`. WidgetKit
only runs sandboxed extensions, and Preen is signed without a developer team, so
the two cannot share an App Group container. Instead the app writes a small
snapshot (`Models/WidgetSnapshot.swift`: app and device names, expiry dates, the
update count) to `~/Library/Application Support/Preen/Widget/status.json` and
reloads the widget's timelines when it changes; the widget's only file access is
a read-only sandbox exception for that folder (`PreenWidget.entitlements`). Keep
anything sensitive out of the snapshot.

## Localization

Turkish is the development language: the string keys in the code are Turkish and
`tr.lproj/Localizable.strings` stays empty. Every new key needs an English entry
in `en.lproj/Localizable.strings`; counts (`%lld`) go in
`en.lproj/Localizable.stringsdict` with `one` and `other` forms. Sentences speak to
the user formally ("siz": *bağlayın*, *seçin*); button and menu titles use the
short form macOS uses (*Ekle*, *Seç…*).

## Reviewing screens

Debug builds have a snapshot mode that opens the window on sample data, so every
screen can be checked in light and dark without touching your real library,
sources, certificates or devices:

```sh
PREEN_SNAPSHOT=library PREEN_APPEARANCE=dark \
  path/to/Debug/Preen.app/Contents/MacOS/Preen -AppleLanguages "(tr)"
```

Pages: `library`, `allApps`, `source`, `certificates`, `devices`, `install`,
`addSource`, `tweaks`, `addTweak`, `installTweak`, `importCertificate`, `addDevice`, `guide`, `settings`, `backup`,
`restore`, `restoreSummary`, `settingsRefresh`, `menuBar`, `appData`. Capture the
window with `screencapture -l <window id>`. Release builds ignore these variables.

## Tests

Unit tests live in `PreenTests/` (Swift Testing) and cover the logic that is easy to
break: version comparison and update matching, source parsing, platform detection
from Info.plist, certificate and device filtering, diagnostics redaction, the
`.preenbackup` format (round trip, wrong passwords, edited, reordered and cut-off
files) and its merge rules, device app classification, the results of opening an app
with JIT, `preen://` links, signing options, system version checks, install records across
updates, and the stored signing files. The Rust crate has its own tests
(`cargo test --release` in `Preen/Vendor/preen-idevice`), including the debugger's side
of the JIT requests against a scripted debug server. Run them with:

```sh
xcodegen generate
xcodebuild test -project Preen.xcodeproj -scheme Preen -destination 'platform=macOS'
```

Preen.app is the test host. While tests run it starts as a bare app
(`Support/TestEnvironment.swift`): no window, no menu bar extra, no Sparkle, no device
polling, no network, no notifications and no widget snapshot, and nothing is read from
or written to `~/Library/Application Support/Preen` or the Keychain. Tests build their
own models from sample data; keep new tests that way, and prefer pure functions that
take plain values over code that needs the running app.

`scripts/check.sh` runs fast checks that need no build: every `.strings`,
`.stringsdict` and `Info.plist` parses, no `Localizable.strings` key appears twice,
and every translation has the same format specifiers (`%@`, `%lld`) as its key. To
check that a built app holds no build machine paths:

```sh
scripts/check.sh --leaks build/Build/Products/Release/Preen.app
```

Both run in CI.

## Tweak repositories

`TweakRepoLoader` reads flat APT repositories (`Packages`, optionally packed, next to
`Release`); ones with a `dists/` tree are not supported. A package is listed when it is free,
built for `iphoneos-arm64` or `iphoneos-arm`, has a SHA-256 and changes apps, which its
section or a dependency on a hooking library shows. `TweakPlan` follows dependencies across
the added repositories and skips names that belong to a jailbroken system. Downloads are
cached in `~/Library/Caches/Preen/Tweaks`; installs keep their own copies in `SigningFiles`.

## Tweaks and ElleKit

Tweaks expect a hooking library on the device. When an injected file links to one that
neither the app nor the user provides, `Services/BundlePatcher.mm` adds ElleKit as
`Frameworks/CydiaSubstrate.framework` (iOS apps only; ElleKit needs iOS 15 or later).

`Preen/Vendor/ElleKit` holds the built library, its license and the framework's
`Info.plist`. It is built from source at a pinned commit; to move to another version, change
the version and commit in `scripts/build-ellekit.sh`, run it and commit the result.

## Third-party licenses

Preen.app contains code under MIT, BSD, Apache-2.0, MPL-2.0, zlib and LGPL licenses (Sparkle,
OpenSSL, zsign, zlib, MiniZip, ElleKit and the Rust crates of the device library). Those licenses
require their text to ship with the app, so `Preen/Resources/ThirdPartyLicenses.txt` is
bundled and shown from Help > Third-Party Licenses and Settings > About.

The file is generated, never edited by hand:

```sh
scripts/third_party_licenses.py          # after building once, so Sparkle's checkout exists
scripts/third_party_licenses.py --check  # what CI and build-dmg.sh run
```

It lists the crates linked into the app (normal dependencies for aarch64-apple-darwin),
groups crates that share a license text, and uses the standard texts in
`scripts/licenses/` for the few crates published without a license file.

## Website

The site in `site/` is static and served by GitHub Pages. The page exists once per language
(English at the root, `tr/`, `de/`, `es/` and `fr/`), generated from one template:

- `site/src/index.template.html`: the page with `{{key}}` placeholders
- `site/src/strings/<lang>.json`: the text per language; English is the source and every
  language must have the same keys and keep the markup of each value
- `site/src/llms.template.txt`: the source of `site/llms.txt`, a plain text summary of Preen
  ([llmstxt.org](https://llmstxt.org)); features and FAQ come from the English page text

The structured data for search engines (schema.org) is built from the same text by
`structured_data()` in `scripts/build_site.py`; add only what the page itself says.

After changing the page or its text, run `scripts/build_site.py` and commit the generated
pages; `scripts/check.sh` (and CI) fails when they are out of date. Screenshots per language
live in `site/assets/<lang>/`; a language without them falls back to the English ones.

