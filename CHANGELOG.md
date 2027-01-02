# Changelog

All notable changes to Preen are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the
project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html). While the major
version is 0, minor versions may include breaking changes.

## [Unreleased]

## [0.7.0] - 2027-01-02

### Added
- **Installing on the iPhone without Wi-Fi:** Preen for iPhone can install or update a single app
  over mobile data when it is signed with your own certificate or a paid Apple ID. iOS asks you to
  confirm, and Preen checks the result the next time the phone is on Wi-Fi. For this the app's
  name, bundle ID and version are sent to `install.getpreen.app`, which does not store them.
- **Apple TV from the iPhone:** Preen for iPhone pairs with an Apple TV on the same Wi-Fi, signs
  tvOS apps and installs them there, without the Mac. The name, the version and the extensions of
  an app can be changed on the way, and Preen remembers this for the next version. Apps signed
  with an Apple ID can be renewed from the phone without installing them again, and Preen reminds
  you before one runs out. Renewing on the iPhone, by hand or with the shortcut, also extends the
  Apple TV apps that run out soon, when the Apple TV is on.
- **A second copy of an app:** install an app again next to the first, for example for a second
  account, on the iPhone and the Mac. The copy has its own name, data and login, and is renewed and
  updated on its own. Some apps do not work as a copy. With your own certificate this needs a
  profile that is valid for all apps (wildcard).
- **Help with problems:** many messages now have a button for the step that helps, such as signing
  in again, trying again or looking for an update. You can share (iPhone) or copy (Mac) a short
  report without account, device and app names. Preen never sends it anywhere by itself.
- **Extension profiles:** a certificate of your own can have further profiles for app extensions
  with an App ID of their own. Preen picks the one that fits each extension, on the Mac and on the
  iPhone, and keeps them in backups.
- Apps with a VPN can be signed with a **paid Apple ID**. When an app or one of its extensions
  asks for Network Extensions or Access Wi-Fi Information, Preen turns these on for its App ID,
  and an app with a VPN gets an App ID and a profile for each of its extensions. Renewing on the
  iPhone renews all of these profiles. No other app changes.
- **Sign for notifications**, an option for paid Apple IDs on the Mac and the iPhone. Preen gets a
  distribution certificate and an Ad Hoc profile, turns on Push Notifications for the App ID and
  keeps the app's own bundle ID, which some apps such as Regram need to receive push
  notifications. Such an app cannot be next to its App Store version or be opened with JIT.
- With a free account, Preen says before the install that an app's VPN will not work, because
  Apple allows it only with a paid account.

### Changed
- Apple TV apps signed with an Apple ID are refreshed from the Mac with a new profile instead of a
  new install. Preen installs again when that is not enough.
- On the Mac, "Install as a separate app" is now "Install as second copy" and picks the bundle ID
  and the name for you.
- Exported diagnostics no longer contain team IDs.

### Fixed
- Preen no longer says that the password is wrong when Apple refuses a sign-in for another reason.
  It shows Apple's own message and can look for a Preen update.
- Error messages on the iPhone and the Mac name a cause only when it is known.
- Pairing a device wirelessly with a second Mac or with Preen for iPhone no longer ends its pairing
  with the first one. A device that forgot this Mac is now reported as such.
- Preen for iPhone no longer takes the tvOS build of an app in a source for the iOS app with the
  same bundle ID on your iPhone. It had offered to open the iOS app, or to update it with the tvOS
  build. Apps for Apple TV are now labeled.
- Preen for iPhone can update apps signed under the wildcard App ID of your paid Apple ID. It had
  said that they were signed with another identity, or had put a second copy next to them.

## [0.6.1] - 2027-01-02

### Fixed
- Signing in with an Apple ID works again, on the Mac and on the iPhone. Since 1 January 2027
  Apple had refused it with "The Apple ID email address or password is wrong", also when both
  were right.

## [0.6.0] - 2026-12-29

### Added
- **Preen for iPhone:** the Mac app can install a small Preen on your iPhone that renews your
  apps there over Wi-Fi, without the Mac. It shows how long each app still opens, reminds you
  before one stops, and installs apps from sources, files and links. An .ipa in the Files app
  has a button that opens it in Preen.
- It looks for new versions in your sources, also in the background when iOS allows it, tells
  you about them and updates one app or all of them. A Shortcuts action renews every app.
- A reminder has a button that renews every app, and so does the menu of Preen's icon on the
  Home Screen.
- Settings, Automatic Renewal adds a ready-made shortcut that renews your apps every three
  days and leads through the steps (iOS 27), or explains how to make one in Shortcuts.
- The link `preen://renew` opens Preen on the iPhone and renews every app.
- My Apps can be searched and sorted by time left or name, from four apps on.
- Turn the update notifications of a single source off, on its page or in the list of sources.
  The first row there moves aside for a moment to show that it can be swiped.
- Swipe an app to renew or remove it and a certificate to delete it, and drag your sources
  into the order you like.
- Change an app's name, icon and version number when you install it, allow older iOS versions
  and set the other options that need no files from the Mac. Both apps share the choices.
- Open, update or remove an installed app right from its page in the sources. Apps signed from
  now on can always be opened there; earlier ones when they have a link of their own.
- Go back to an older version of an installed app from the list of all its versions. The app
  keeps its data, and Preen offers only versions newer than those known then.
- The card of an installed app leads to its page in the source.
- Skip a version of an app, or turn its updates off. The choice also applies on the Mac.
- **On the iPad (experimental):** the same app with a layout for wide screens, both
  orientations and resized windows. It has not been tried on a real iPad yet.
- Both apps welcome you on the first start and show what Preen does. On the iPhone and iPad three
  moving pages show renewing, installing and reminders; Settings, About plays them again.
- `preen://` links that add a source work on the iPhone too, and in more forms:
  `preen://source?url=…`, `preen://altstoresource?url=…` and `preen://source/https://…`.
- It signs with a free or paid Apple ID or with your own certificate, and can also be set up
  without Preen on a Mac, from a pairing file made on any computer.
- When both are on the same network, the Mac sends the phone what it needs and takes over what
  the phone renewed or installed. The Apple ID password never leaves the Mac.
- If you choose to, the Mac also sends your own certificates with their keys and passwords to
  the phone, so that you need not add them there again.
- The Mac shows when Preen on an iPhone can be updated: in the sidebar, on the device, in the
  menu bar panel and with a notification.
- When an iPhone does not trust this Mac yet, Preen asks for the cable before it installs itself
  there. The hint goes away once the iPhone trusts the Mac.
- Preen on the iPhone can update itself, without the Mac: it downloads the new version, accepts
  it only with Preen's signature, and closes while iOS puts it in place. The Mac never replaces
  it with an older copy.

### Fixed
- With a free Apple ID, apps you had installed with another account no longer take up its three
  places on the device page. The iPhone no longer tries to renew them either and says why.
- Two builds of an app that a source lists under one bundle ID were mixed up: Preen could
  install the file of the one downloaded before, or offer the other one as an update.
- Permissions that a source lists by their Info.plist names were missing.

## [0.5.1] - 2026-12-28

### Added
- **Website:** the features section shows what 0.5 added (updates that keep app data, tweak
  repositories, app data backup and the menu bar panel), and the FAQ answers whether tweaks
  need a jailbreak. In all five languages.
- **Website:** structured data for search engines, and `llms.txt`, a plain text summary of
  Preen. Both are built from the page's own text.

### Changed
- **German, Spanish and French reviewed:** about 190 texts in the app were corrected, among
  them literal translations, typos and wrong agreement. Pairing a device, renewing a
  signature and backups now have one name each, and buttons and settings of macOS and iOS are
  called what Apple calls them. The website's texts were reviewed the same way.
- **Libraries updated,** among them the ones that find devices on the network (mdns-sd), run
  the connections (tokio) and encrypt them (rustls).

### Fixed
- In German and Spanish, the button that reloads sources and devices was named like the one
  that renews signatures.
- The website's release notes no longer scroll sideways on phones, and the header, the
  language menu and the announcement fit narrow screens.
- The Turkish website called Preen "not approved by a notary". It now says that macOS blocks
  the first launch, and why.

## [0.5.0] - 2026-12-28

### Added
- **Update and Keep Data:** an app that is on the device under another signature of the same
  team can be updated in place. Preen signs it with the Apple ID under the App ID of the
  installed copy, so iOS accepts it as an update and its data stays; renewals do the same.
  This includes copies signed with a wildcard profile. With an Apple ID every install works
  this way, also on further devices and from Shortcuts; "Install as a separate app" adds a
  second copy instead.
- **Tweak repositories:** Add Source also takes the address of a Cydia or Sileo repository. Its
  free tweaks are listed under Tweaks in the sidebar; "Add to App…" downloads one with the
  packages it depends on, checks the files against the repository's list, says when it is made
  for another app and continues with the install sheet. Repositories are part of backups.
- **Menu bar panel:** a click on the swan in the menu bar lists the apps that have an update,
  each with its platform and an Update button, the running jobs and the installs that renew
  next. The number of waiting updates is shown next to the icon, and a right click opens a
  short menu.
- A new version of Preen itself is announced with a notification and in the menu bar panel
  instead of a window that opens behind other apps.
- Clicking a notification opens what it is about. Settings says so when macOS blocks Preen's
  notifications, and a background sign-in that needs a verification code sends one.
- **Settings > Refresh > Show in Dock:** while a window is open, always, or never.
- **System version check:** Preen compares the iOS, iPadOS or tvOS version an app needs with
  your device before the download, picks the newest version the device can run, and does not
  offer updates that none of your devices with the app can run.
- **Update All** (Library, View menu and menu bar panel) updates every app on the connected
  devices that have it, with the signature and options of its last install. **Refresh All
  Signatures** renews everything at once. Both say what had to be left out and why.
- **Skip This Version** hides one update, and **Show updates** in an app's details turns
  them off for that app.
- Install on several devices at once: the install sheet lists the other connected devices.
- The Apple ID page lists the account's App IDs, the app that uses each one and when its
  place is free again.
- **App data backup:** save the files and settings of a development-signed app from its row
  on the Devices page and put them back later. Removing an existing copy before an install
  can carry its data over; nothing is removed unless the backup is complete.
- Source pages can be sorted by name, last update or size, and filtered by category.

### Changed
- **Simpler install sheet:** it shows the app, the version, the device and one line that says what
  will happen; the button reads Update, Install or Install Separately to match. Signing, further
  devices, JIT and the advanced options are under Options, which names the signature in use.
- **Library:** an app's page starts with its installs, one row per device with the date its
  signature runs out. Refresh Now, automatic refresh, Open with JIT and Forget Record are in the
  row's menu, and the other details open on request.
- Tweaks no longer need a separately added hooking library: Preen adds ElleKit to iOS apps
  when an injected file needs one and the app does not have it yet.
- Preen leaves the Dock when its last window closes and keeps running in the menu bar. Opened
  at login, it starts there without a window.
- Rows of apps with an update show the new version number, and their symbols stay visible on
  a selected row.
- **New app icon:** a swan preening its wing, in indigo and coral, with its own dark look.
  The widget's accent color and the website follow the same colors.
- **Website:** the features section introduces wireless pairing and Open with JIT with a
  small demonstration each, the FAQ answers how to install over Wi-Fi and why JIT lasts for
  one launch, and the header marks the section being read. In all five languages.

### Fixed
- Signing in with an Apple ID failed with "wrong e-mail address or password" although both were
  right: since late December 2026 Apple refuses sign-in requests that do not name the app they
  come from. The first sign-in after this update may ask for a verification code again.
- Signing an app for an Apple TV with an Apple ID failed with "404 Not Found": Preen asked Apple
  for the devices and profiles at addresses that do not exist for tvOS.
- Usage on the Apple ID page kept loading forever after Preen was opened again. The page now
  signs in when it has to, and says why when the details cannot be loaded.
- When macOS does not let Preen read a saved password, Preen says so and what to choose. It used
  to say that no Apple ID was signed in, sign with an empty certificate password, or leave the
  certificate out of a backup without a word.
- The install sheet said that an app had to be removed first whenever another certificate was
  chosen. It now compares what iOS compares, the application identifier, with the copy on the
  device; certificates that share it update the app directly, and an install iOS would refuse
  cannot be started. Renewals no longer pick a certificate iOS would refuse.
- The install sheet found no device until the Devices page had been opened. It now looks for
  devices itself, and selects the last used one as soon as it answers.
- An app that was just installed was missing from the device's app list until the list was
  loaded again by hand.
- An app deleted on the device stayed among its installs in the Library and could be put back
  by an automatic renewal. Preen now forgets such installs once the device has listed its apps.
- An IPA that still has the App Store's encryption is recognized before signing, with an
  explanation, instead of being installed as an app that does not open.
- A finished job names the libraries an injected tweak needs and the app does not have.
- Loaders and safe mode files in jailbreak packages are no longer injected into apps.
- The website no longer scrolls sideways on phones, where the screenshot tabs were wider
  than the screen.
- Updating, downloading or importing an app again cut its installs off from the Library, so
  they disappeared from the app's page and automatic refresh stopped with "the IPA is no
  longer in the Library". Installs that were cut off before are connected again.
- Updating an app forgot its tweaks, name, icon and bundle identifier. The install sheet and
  the Shortcuts action now start with the options of the last install.
- Refreshing failed once a tweak, icon or entitlements file was moved or deleted. Preen keeps
  its own copies and includes them in backups.
- The first update notification was lost: it was sent before macOS had asked for permission and
  still counted as announced. Notifications also appear now while Preen is the active app.
- Update checks and automatic refresh start with the app, not with its window, and a check made
  offline is repeated soon instead of hours later.
- An expiring install is renewed when its device connects while Preen has no window open;
  devices were only looked for on the Devices page. A refresh that fails is retried once an hour
  and reported once per reason, not every 15 minutes.
- Opening an app from the menu bar no longer lands on the page that was open last time.

## [0.4.0] - 2026-12-07

### Added
- **Wireless iPhone and iPad (iOS 27):** Add Device > Pair Wirelessly makes the Mac show up
  on the device under Settings > Privacy & Security > Developer Mode > Devices; after you
  enter the code Preen shows, apps can be installed, listed and removed over Wi-Fi. From
  iOS 26.4, Wi-Fi installs need this pairing, because the device only answers a paired
  computer for those requests. iPhones that usbmuxd no longer lists over Wi-Fi are now
  found on the network too, and marked as needing pairing where that applies.
- **Open with JIT:** the app list on a device's page can start a development-signed app
  with JIT allowed: Preen mounts Xcode's Developer Disk Image if needed, launches the app
  suspended, and attaches and detaches the device's debug server. Works over USB (iOS
  17.4 and later) and for devices paired over the network. On A15, M2 and later chips
  with iOS 26 or later the debugger stays attached and prepares the executable memory
  the app asks for (the `brk #0xf00d` requests StikDebug's universal script defined);
  apps without that support cannot use JIT on those devices, and Preen says so.
  The install sheet can open the app with JIT as soon as it is installed (remembered per
  app, and only offered when the signature allows it), and each install in the Library
  has its own Open with JIT button while its device is connected. The first time, Preen
  explains what JIT is for and that it lasts for one launch; the Guide covers it too.

### Fixed
- Selecting an app in a source no longer also selects other apps that share its bundle id
  (a tweak with and without plugins, for example).
- When an app is already on the device with another certificate, the install sheet says
  so before installing and offers the previous method or removing the installed copy; if
  the device still refuses (`MismatchedApplicationIdentifierEntitlement`), the error says
  what to do. Failed installs in Activity now show their whole message.
- Installing an app again now starts with the signing method it was installed with on that
  device, so the installed copy is replaced; choosing another method warns that it adds a
  second copy under another bundle ID.
- A paid developer account that also lists Apple's free provisioning program is no longer
  shown as a free account (wrong "3 apps" limit on the device page and free-account notes).

## [0.3.0] - 2026-11-30

### Added
- **German, Spanish and French** translations, with a language picker in Settings > General
  that lists each language in its own name.
- **Update notifications:** Preen reloads your sources every few hours, compares each
  Library app with the version in the source it came from, and sends one notification per
  new version. Updates show in the Library, the sidebar and the menu bar extra, and
  **Update…** opens the install sheet with the last device and signing method selected.
  View > Check for App Updates (⇧⌘U) checks right away; checks and notifications can be
  turned off in Settings.
- Help > Export Diagnostics…: saves a privacy-safe text report (versions, settings, device
  and install summary, recent messages) for bug reports. It holds no Apple ID, names,
  team ids, full UDIDs or tokens.
- **Richer source pages:** a source shows its icon, subtitle, description and website,
  its featured apps and its latest news. App pages gain a scrolling screenshot strip with
  a larger viewer (arrow keys to browse, Escape to close), the app subtitle, the category
  and the permissions the app declares. Missing or unusual fields in a source are ignored.
- **Shortcuts actions:** Install IPA (with an optional device and signing method, and an
  option to wait until the install finishes), Check for App Updates, Refresh Expiring Apps
  and Library Apps, plus ready-made shortcuts with Siri phrases in Turkish and English.
- **Backup and restore:** File > Back Up… saves sources, settings, imported certificates
  (with their passwords), install records and the Library, optionally with the downloaded
  IPA files, to one `.preenbackup` file encrypted with a password you choose (AES-GCM, key
  from PBKDF2). File > Restore Backup… shows what the file holds and merges the parts you
  pick without duplicating anything. Also in Settings > Backup.
- **Apps on a device:** the device page lists the apps installed on a connected iPhone,
  iPad or Apple TV, with Preen's installs marked and listed first, then apps sideloaded by
  other tools (App Store apps on request). Apps can be removed from there, and with a free
  Apple ID the page shows how many of the device's 3 free-account apps are in use.
- **Open .ipa files from Finder:** "Open With > Preen", dropping files on the Dock icon,
  `open -a Preen app.ipa` and Finder's Services > "Install with Preen" import the files
  into the Library and open the install sheet. Preen registers as an alternate app for
  .ipa files, so it never becomes their default app on its own.
- **Preen updates itself:** Preen > Check for Preen Updates… and a daily background check
  (Sparkle) that can be turned off in Settings > General. Updates are verified with an
  EdDSA signature before they are installed.
- **Widget** for the desktop and Notification Center (small and medium): the installs that
  expire next and the number of available updates. Clicking it opens the Library.
- **Accessibility:** VoiceOver reads each list row (apps, devices, device apps,
  certificates, widget rows) as one item, sidebar counts say what they count, progress
  indicators and icon-only buttons have names, and headings are marked. Escape closes
  every sheet, Delete removes the selected source (with Undo), and Window > Show Activity
  opens the downloads popover. See [docs/ACCESSIBILITY.md](docs/ACCESSIBILITY.md).
- **Tests:** unit tests (source parsing, update matching, platform detection, diagnostics
  redaction, the backup format and its merge rules, device apps, links, signing options)
  and `scripts/check.sh` (localization files, format specifiers, build machine paths in a
  built app), both run in CI.

### Fixed
- The app now includes the licenses of the software it is built with (Sparkle, OpenSSL,
  zsign, zlib, MiniZip and the Rust crates), as their licenses require: Help >
  Third-Party Licenses and Settings > About.
- A paired Apple TV that is switched off or away from the network now shows as offline
  instead of connected. Preen looks for paired Apple TVs on the network in the background.
- App icons, source artwork and screenshots are kept in memory and on disk, so pages seen
  before show their pictures at once instead of downloading them again.
- Screenshot mode no longer overwrites the default signing certificate setting.
- Release builds no longer contain a home folder path in the diagnostics code.

## [0.2.0] - 2026-11-30

### Added
- **Apple ID signing** for accounts without a developer membership: sign in with your
  Apple ID and a two-factor code, and Preen registers the device and creates the
  certificate, App ID and provisioning profile itself.
- A single **Signing** page for both paths (Apple ID and imported certificates), with an
  account page showing remaining App IDs, registered devices and Apple-side certificates
  that can be revoked.
- **Signing modes**: sign with a certificate, sign ad hoc, or install an IPA without
  re-signing; install on a device or save the signed IPA to a file.
- **Advanced options**: app name, bundle ID, version and icon; older system versions,
  iPhone/iPad restrictions, file sharing, removing extensions and the Watch app; custom
  entitlements; `.dylib`, `.framework`, `.bundle` and `.deb` injection; any `Info.plist` key.
- **Automatic refresh** of installs before their signature expires, with notifications.
- A **menu bar extra** that keeps Preen running in the background, and an option to open
  at login.
- A live **device log** window for iPhone, iPad and Apple TV.
- A **job queue** with a Stop button in the Activity popover.
- Platform detection (iOS or tvOS) from the remote IPA before downloading; the install
  sheet only offers matching devices and certificates.
- A redesigned three-column window with menu commands and keyboard shortcuts, context
  menus, drag and drop of `.ipa` files, and a separate Signing Guide window.
- File > Show Downloads Folder.
- A new app icon made with Icon Composer: an app landing on a phone, with the system's
  light, dark, clear and tinted looks on macOS 26 and later.

### Changed
- Downloads are added to the Library as soon as they finish and are reused for later
  installs of the same version.
- The Signing Guide covers free and paid accounts, Xcode and developer portal routes,
  Developer Mode, finding a device UDID and common install failures.
- Turkish text uses the formal form of address; the English translation was rewritten
  with proper plural forms.

### Fixed
- The app no longer freezes at launch with the menu bar extra enabled.
- The offline source cache now survives relaunches; malformed apps no longer break a
  whole source; HTTP error pages are no longer saved as IPAs.
- The team ID is read correctly from certificates; profiles that do not include the
  certificate are rejected at import; enterprise profiles are accepted.
- iOS and tvOS builds that share a bundle ID no longer overwrite each other.
- A panic in the device backend no longer crashes the app; Apple TV connections and
  device queries time out instead of hanging; pairing records are written atomically
  with owner-only permissions.
- Many smaller issues in downloads, signing and installation.
- Release builds are stripped and no longer contain paths from the build machine.

## [0.1.0] - 2026-07-16

### Added
- AltStore-compatible sources, IPA download and local IPA import.
- Certificate import (`.p12` and `.mobileprovision`) and code signing with zsign.
- Installation over USB and Wi-Fi, and native Apple TV pairing.
- A Library of downloaded, signed and installed apps.
- English and Turkish localization.

[Unreleased]: ../../compare/v0.7.0...HEAD
[0.7.0]: ../../compare/v0.6.1...v0.7.0
[0.6.1]: ../../compare/v0.6.0...v0.6.1
[0.6.0]: ../../compare/v0.5.1...v0.6.0
[0.5.1]: ../../compare/v0.5.0...v0.5.1
[0.5.0]: ../../compare/v0.4.0...v0.5.0
[0.4.0]: ../../compare/v0.3.0...v0.4.0
[0.3.0]: ../../compare/v0.2.0...v0.3.0
[0.2.0]: ../../compare/v0.1.0...v0.2.0
[0.1.0]: ../../releases/tag/v0.1.0
