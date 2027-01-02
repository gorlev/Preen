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

Pages: `library`, `allApps`, `source`, `certificates`, `devices`, `install`, `installCopy`,
`addSource`, `tweaks`, `addTweak`, `installTweak`, `importCertificate`, `addDevice`, `guide`, `settings`, `backup`,
`restore`, `restoreSummary`, `settingsRefresh`, `menuBar`, `appData`, `phoneClient`,
`phoneClientInstalled`, `phoneClientUpdate`, `appleSignIn`, `appleSignInRefused`, `activity` (add `PREEN_SNAPSHOT_APPLEID=1` for a signed-in account). Capture the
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

## Errors and problem reports

A message states a cause only when the error proves it; otherwise it says what failed. Apple's
sign-in codes are sorted in `src/appleid.rs` (`auth_failure`): only -20101 and -22406 mean a wrong
password. Any code not listed there is `signInRefused`, among them -20970, which an outdated
client gets with the right password too. The original text and code always stay with the error.

A problem has at most one button, for a step the app already has and that removes nothing:
`JobProblem.action` on the Mac, `PhoneProblem.action` (`Model/ProblemAction.swift`) on the phone. A
failed job can be repeated unless it would remove the installed copy or write a file
(`InstallRequest.canRepeat`).

`Services/ProblemReport.swift`, used by both apps, makes the short report the user can copy or
share; Preen sends it nowhere. Names the app knows are passed in and removed, ids, addresses and
paths are recognized by their form, and `Redactor`, which Help > Export Diagnostics uses too,
comes last. Show `PhoneProblem.technicalText` rather than `details`, so that a failure without
any details still has its name there.

## Tweak repositories

`TweakRepoLoader` reads flat APT repositories (`Packages`, optionally packed, next to
`Release`); ones with a `dists/` tree are not supported. A package is listed when it is free,
built for `iphoneos-arm64` or `iphoneos-arm`, has a SHA-256 and changes apps, which its
section or a dependency on a hooking library shows. `TweakPlan` follows dependencies across
the added repositories and skips names that belong to a jailbroken system. Downloads are
cached in `~/Library/Caches/Preen/Tweaks`; installs keep their own copies in `SigningFiles`.

## Apps with a VPN

Usually an app and its extensions share one App ID and one profile, which also saves App IDs of
free accounts. An app with a network extension is different: with an Apple ID of a paid team,
the app and each extension get an App ID and a profile of their own, all in one app group.

- `Services/AppCapabilities.swift` reads what an `.ipa` asks for: the entitlements in the
  signatures, and the kind of each extension for files without one. Both apps compile it.
- `requested_profiles` in the Rust crate turns on what a profile lacks. Which capability an
  entitlement belongs to comes from Apple's own list, not from a table. App IDs that existed
  before Preen (an install in place of another copy) are never changed; if one lacks Network
  Extensions, nothing is installed.
- zsign gets the extensions' profiles by bundle id (`ZBundle::SetExtensionAsset`) and writes each
  one before it seals the extension.
- `InstallRecord.capabilities` keeps the list, so that a renewal on the phone asks for and
  installs all of the profiles.

An app that only asks for Access Wi-Fi Information keeps its single App ID.

## Extra profiles of a certificate

A certificate of the user's own has one main profile, which always signs the app. It can have
more of them (`SigningCertificate.extraProfiles`, `PhoneCertificate.extraProfiles`) for
extensions with an App ID of their own.

- `ExtraProfile.choice` picks one for each extension: the exact App ID, then the longest wildcard,
  the main profile among them. Expired profiles and ones without the device are passed over.
  Without a match the extension is signed with the main profile. Both apps compile it.
- `AppCapabilities.extensionIdentifiers` gives the bundle ids as they are signed. They have to
  match what `BundlePatcher` writes.
- `InstallRecord.extensionIdentifiers` notes the extensions that got an extra profile, and
  `expiresAt` is the earliest end of all profiles used. Automatic renewals wait until the
  certificate has a later one for each of them. Only another certificate may sign such an extension
  with its main profile, because it may be all that keeps the app itself open.
- A certificate imported again takes over the extra profiles of its earlier import.
- They are in backups and go to the phone with their certificate. Versions before this ignore them.

## Signing for notifications

The servers of an app send push notifications to its bundle id in the production environment,
which needs a distribution certificate. `SigningOptions.pushNotifications` turns this on; it
works only with an Apple ID of a paid team and not on Apple TV.

- `AppCapabilities.needed` then adds `aps-environment` to what the app itself needs. In the Rust
  crate that entitlement alone decides about distribution signing (`needs_distribution`), and
  as it is in `InstallRecord.capabilities`, renewals ask for the same kind of profile.
- The App ID is `<bundle id>.<team>` as usual, because the original one belongs to the app's
  developer, but the app keeps its original bundle id. A copy with the team id at the end stays
  next to it; one from the App Store has to be removed first.
- `appleid/distribution.rs` asks Apple's newer service (`services/v1`) for the certificate and
  the Ad Hoc profile. The certificate is for the private key the development certificate has, so
  the iPhone gets it like any other. A renewal only looks it up, and nothing is ever revoked.
  The profile is named `Preen Ad Hoc: <App ID>`; one that no longer fits is deleted and made again.
- Without `get-task-allow` there is no JIT, and data cannot be copied into the app.

Apps that check more than this, WhatsApp for example, get no notifications either way.

## Second copies

An app can be installed a second time next to the first, for another account.
The copy is told by its bundle id alone (`AppCopies.swift`, which both apps
compile): `org.example.app.copy2`, or `org.example.app.copy2.<TEAM>` once Apple
ID signing has added the team. The lowest free number is used. Nothing is noted
in records or in what the Mac and the phone send each other, so their files are
as before, and each side knows the other's copies.

- The Mac puts the id and the name ("App 2") into `SigningOptions`, where the
  Bundle ID field of the advanced options is too. Renewals and updates sign with
  the options of the record, so a copy stays one. Its Library entry is that of
  the app, which makes skipping a version on the Mac count for both.
- The phone keeps the id of the .ipa in `IncomingApp` and works out the copy's
  (`wantedIdentifier`) each time it is needed, so that a list read in between
  cannot make it replace anything. The copy's `AppOrigin` names the app itself;
  that is how its updates are found.
- Whatever looks for "the installed app" of a file or source entry leaves copies
  out. They are updated as themselves, or when the user picks one in the sheet.

Apple ID signing gives a copy its own App ID, which takes one of a free
account's three places and ten App IDs a week, and with it an app group of its
own. Profiles, however, allow any keychain group of the team (`TEAM.*`), and
zsign copies that into the app as it is: every app of a team shares that one
group, and two copies would find each other's logins. A copy is therefore signed
with `separatesData` (`ZsignBridge`), which writes `<TEAM>.<bundle id>` instead,
for its extensions too. Apps that are not copies keep what they have, since
another group would lose the logins of the installed ones. Custom entitlements
are never changed.

Under a wildcard profile the `application-identifier` is narrowed the same way,
because it is a keychain group as well, and the profile's app groups are left
out. Devices then list the copy under that id while records name the profile's;
`AppCopies.profileIdentifier` brings the two together where a list is read. A
certificate whose profile is for one App ID signs no copy.

A copy cannot be signed for notifications, which needs the app's own bundle id.
Both copies answer the same URL schemes, and iOS picks one of them.

## Tweaks and ElleKit

Tweaks expect a hooking library on the device. When an injected file links to one that
neither the app nor the user provides, `Services/BundlePatcher.mm` adds ElleKit as
`Frameworks/CydiaSubstrate.framework` (iOS apps only; ElleKit needs iOS 15 or later).

`Preen/Vendor/ElleKit` holds the built library, its license and the framework's
`Info.plist`. It is built from source at a pinned commit; to move to another version, change
the version and commit in `scripts/build-ellekit.sh`, run it and commit the result.

## Preen on the iPhone

The Mac app can install a phone version of Preen that renews apps on the phone itself. Its
project is in `PreenMobile/`. To include it in the Mac app, build it first:

```sh
scripts/build-mobile.sh     # writes build/mobile/PreenMobile.ipa (unsigned, not committed)
xcodegen generate           # then build Preen as usual
```

A build phase copies the file into the Mac app when it exists. Without it the Mac app builds
the same and the device page does not offer the feature; CI builds it this way.
`scripts/build-dmg.sh` runs the script, so releases contain the phone app, and
`scripts/check.sh --leaks` also checks the files inside it.

- `Services/PhoneClient.swift`: installing it like any other app, and the sync. Which phones
  qualify, how renewals are merged and when something has to be sent are plain functions.
- `Services/PhoneClientService.swift`: the calls into the Rust crate and the temporary folder
  for a transfer. The folder holds the Apple session, so it is owner-only and always deleted.
- `Models/PhoneTransfer.swift`: the files both apps exchange. Both apps compile it.
- `Services/PhoneAppFeed.swift`: the published builds in `site/source.json` and the check of their
  signature. Both apps compile it.

Preen on the phone replaces itself (`PreenMobile/Model/PreenUpdate.swift`). iOS puts a new version
of a running app in place only once that app has quit, so `preen_local_replace_self` returns when
iOS waits for that, and Preen quits. What was installed is noted before (`PreenInstall` in
`phone.json`); the next start compares it with the version that runs, then tells the Mac or says
that the update did not work.

The Mac syncs when a phone with Preen connects, before renewing installs that are due, and
after the last job or a removal. It first reads `phone-state.json` and moves the expiry dates
of its records forward, so an app the phone renewed is not renewed again, then sends the
account and the records if they differ from what was last sent. The Apple ID password is never
sent. Sync failures are only shown for the first transfer and for "Yeniden Eşitle".

A version skipped or updates turned off on the phone go to the Mac in `phone-state.json`, each
with the time it was chosen (`UpdateChoice`). The Mac takes them into its Library before it
sends anything, unless the same app was changed there later; the phone keeps a choice until a
transfer says the same or names a later change (`UpdateChoice.isSettled`), also while the Mac
has no Library entry for the app.

The phone app also works without a Mac that has Preen. In `PreenMobile/PreenMobile/`:

- `Model/PhoneModel+Setup.swift` and `Services/PairingRecord.swift`: setup from a pairing file
  made on any computer. A later transfer from a Mac adds to what the phone has.
- `Model/CertificateRules.swift` and `Services/CertificateStore.swift`: the user's own
  certificates. Files stay in the app's private folder, passwords in the Keychain of this
  device. A certificate is one serial with one application identifier; only a later profile
  for the same pair renews an app.
- `Model/PhoneModel+SignIn.swift`: signing in for the first time, and creating a certificate
  for the account after the user agreed. Nothing is ever revoked.

The user's own certificates travel only from the Mac to the phone, and only when the user asks
for it (`AppModel.sendCertificates`, or the switch in the install sheet). They go inside
`transfer.json` with every transfer until the phone names the request in `phone-state.json`,
because each transfer replaces the one before. The phone checks them like any other, takes them
over and deletes the file; it keeps what it has unless the new profile lasts longer. Never log
or hash them. The Mac recognizes
an app the phone signed by the certificate's serial, and renews it only with the same one.

The phone's own services answer only on Wi-Fi. Without it the install sheet can still install a
new app or one update through iOS's web install (`Model/PhoneModel+WebInstall.swift`), if it is
signed with the user's certificate or by a paid team:

1. `InstallServer` serves the signed `.ipa` on 127.0.0.1, under a random port and token.
2. iOS takes the manifest only over https, so `WebInstallRules.service` returns it. It is sent the
   app's name, bundle id, version and that loopback address; the install sheet says so first.
   Preen reads the manifest itself before it opens the `itms-services` link.
3. iOS asks the user and fetches the file. Once all of it was sent, the install is noted as a
   `WebInstall` in `phone.json`, together with the record it replaces.

iOS reports no result, so the next time Preen reads the phone it confirms the install or puts the
old record back (`WebInstallRules.settle`), after ten minutes at the earliest if the app is not
there. Until then the list says that it is not confirmed and the Mac is not told. Renewing,
"Tümünü Güncelle", removing apps and Preen's own update need Wi-Fi.

Every build of the phone app has its own build number. The transfer names the version and
build in the Mac app, so the phone can say that a newer one is ready there; it also looks for
new releases in the appcast. Only the Mac installs them. `PhoneSync.findPhoneUpdates` finds
the phones with an older Preen for the badge, the menu bar panel and one notification each.

Apps signed with a certificate the phone does not have show their new versions too, but are
updated on the Mac. `PhoneModel.updateAll` installs the others one after the other.

The options page of the install sheet (`Views/OptionsPage.swift`) changes the name, icon,
version number and the four switches of `SigningOptions`; `Models/PhoneOptions.swift` lists
them for both apps. An install made on the phone sets `optionsSetOnPhone`, and only then the
Mac takes these options over, cleared ones too; its tweaks, entitlements and Info.plist keys
stay. A custom icon is a file on either side, so records name it by `iconID` while they
travel. The picture goes along as a 512 px PNG in `icons`: from the Mac unless the phone lists
it in `knownIcons`, from the phone as long as a Mac has to hear of the install. The Mac keeps
it in `SigningFileStore`, the phone in its private folder until no record uses it.

A source may list several builds of an app under one bundle id. They are told apart by name,
in lists, updates (`UpdateRules.candidates`) and downloads.

The phone app has its own tests, which also run in CI. They need an iPhone simulator:

```sh
rustup target add aarch64-apple-ios-sim
scripts/build-openssl-ios.sh   # once
scripts/test-mobile.sh         # or with the id of a simulator
```

The simulator shows any screen with made-up data: launch the app with `--sample <name>`, see
`App/SampleData.swift`.

One build runs on the iPhone and the iPad. Texts that name the device have a form for each in
the `Localizable.stringsdict` files (`NSStringDeviceSpecificRuleType`); in the Mac app,
`Device.Kind.naming` turns a text about the iPhone into one about the iPad.

iOS opens another app only by a URL scheme. Both apps therefore add `preen-app-<bundle id>` to
what they sign (`addsOpenScheme`), and `AppLink` picks the link for the Open button.

### Apple TV from the phone

The phone pairs with an Apple TV and installs tvOS apps on it with the same Rust code as the Mac:
pairing, the RemotePairing link and its userspace TCP stack, so no VPN is involved.

- iOS gives raw multicast only to apps with a special entitlement. `Services/NearbyServices.swift`
  therefore browses with the system's Bonjour API and hands the resolved services to
  `src/nearby.rs`, where the paired device is found by its auth tag. It has to browse for as long
  as a call that looks for an Apple TV runs; `LiveAppleTVBackend` sees to that. The Mac never
  hands anything over and keeps using `mdns-sd`. Both service types are in `NSBonjourServices`.
- `Model/AppleTVModel.swift` has pairing, the list (`apple-tv.json`) and the tvOS certificates,
  each in a place of its own. Pairing records are in the `AppleTV` folder, protected like the rest.
- `Model/PhoneModel+AppleTV.swift` installs. An app counts as one for Apple TV only when its
  `UIDeviceFamily` has 3 and neither 1 nor 2. Nothing of it reaches `phone.json` or
  `phone-state.json`. Every install and listing opens a new link.
- The install sheet has the options page of the iPhone apps without what tvOS cannot use
  (`SigningOptions.forAppleTV`): `BundlePatcher` does not replace the layered icons. `AppleTVApp`
  keeps the options for the next install.
- `Model/PhoneModel+AppleTVRenewal.swift` renews as on the phone: a new tvOS profile for the same
  App ID and certificate goes to the Apple TV's profile service (`com.apple.misagent`) over the
  RemotePairing link, and the app counts as renewed once the Apple TV lists that profile. The
  Apple TV does not tell which certificate signed an app, so the one noted at the install is
  compared; apps without that note have to be installed once more. Apps signed with the user's own
  certificate are not renewed.
- "Tümünü Yenile" and the Shortcuts action go on with the Apple TVs once all of the phone's own apps
  are done and noted (`startRenewingAppleTVs`): only apps that run out soon (`AppleTVRules.isDue`),
  without any sheet, with one try per Apple TV and no new app after 25 seconds. A sleeping Apple TV
  is no error. Reminders (`expiry.tv.*`) announce the next app that runs out all the same.
- Sources do not say what a build is for, and the tvOS build of an app often has the bundle id of
  the iOS one. `SourcesModel.identify` reads it from the Info.plist behind the download address,
  only for entries that share a bundle id with an installed app and for an app's page that is
  open. The answers are kept in `sources.json`; a downloaded file corrects them. Everything that
  compares an entry with an installed app goes through `SourcesModel.isForPhone`: until there is
  an answer, only the entry the app came from counts as that app.

### Renewing on an Apple TV from the Mac

`Services/AppleTVRenewal.swift` does the same on the Mac for Apple TV apps an Apple ID signed, also
when the user asks. `Services/ProfileRenewal.swift` has the checks of both apps: the App ID, the
certificate noted at the install, and a later date on the Apple TV afterwards, which becomes the
record's `expiresAt`. If anything does not fit, the same job signs and installs the app again. It
stops instead when the Apple TV does not answer or Apple cannot be asked, because installing would
fail as well. A Library with a newer version than the Apple TV has still leads to an install. iPhones
and iPads are always renewed by installing.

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

