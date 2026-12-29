# Releasing

Preen uses [Semantic Versioning](https://semver.org): `MAJOR.MINOR.PATCH`. While the major
version is 0, a minor version may contain breaking changes.

## Checklist

1. **Update the version** in `project.yml`:
   - `MARKETING_VERSION` — the user-visible version, for example `0.3.0`
   - `CURRENT_PROJECT_VERSION` — the build number; increase it by one for every release

   The iPhone app gets the same version from `scripts/build-mobile.sh`.
2. **Update the changelog**: move the entries under `Unreleased` in `CHANGELOG.md` into a
   new section `## [x.y.z] - YYYY-MM-DD`, and update the comparison links at the bottom.
3. **Update the version badge** in `README.md`.
   On the website, update the “New” line in the hero (`hero.02` in every
   `site/src/strings/<lang>.json`) to the release's headline features and run
   `scripts/build_site.py`. The download buttons, version, size and the What's New dialog read the
   latest GitHub release on their own.
4. **Build and test**:
   ```sh
   (cd Preen/Vendor/preen-idevice && cargo test --release && cargo clippy --release)
   xcodegen generate
   xcodebuild -project Preen.xcodeproj -scheme Preen -configuration Release build
   ```
   Install the build and check signing with an Apple ID and with a certificate, an install
   over USB, and the main screens in light and dark appearance. Install Preen on an iPhone
   from the device page, and renew and install an app there.
   If a dependency changed (Cargo.lock, Sparkle, OpenSSL or zsign), regenerate the bundled
   license list with `scripts/third_party_licenses.py` and commit it; `build-dmg.sh`
   refuses to package an out-of-date list.
5. **Commit**: `Release x.y.z`.
6. **Tag**: `git tag -a vx.y.z -m "Preen x.y.z"`.
7. **Build the disk image**: `scripts/build-dmg.sh` produces `Preen-x.y.z.dmg`.
8. **Sign it for in-app updates**: `scripts/release-appcast.sh Preen-x.y.z.dmg` signs the
   disk image with the Sparkle key and adds an entry to `site/appcast.xml` (see below).
   Then run `scripts/release-ipa.sh`: it signs the iPhone app inside that Preen.app with the
   same key, writes `Preen-iOS-x.y.z.ipa` and adds the version to `site/source.json`.
   `PREEN_NOTES="…"` adds a text about it that the iPhone shows before the update.
9. **Publish**: push the commit and the tag, then create a GitHub release for the tag
   with the changelog section as notes and the disk image and the `.ipa` attached. Both must
   be uploaded unchanged: their signatures cover every byte.
10. **Publish the appcast**: commit `site/appcast.xml` and `site/source.json` (`Add x.y.z to the appcast`) and
    push it after the release exists. The website workflow deploys it, and installed
    copies of Preen find the update within a day, or at once with
    **Preen > Check for Preen Updates…**.

## Releasing the iPhone app alone

A fix that concerns only the iPhone needs no new Mac app. Preen on the iPhone finds the
version in `site/source.json`, downloads it, checks its signature and replaces itself.

1. Choose a version higher than the last one of either app, for example `0.6.1` after
   `0.6.0`. The next Mac release has to be higher again, so that its copy counts as newer.
2. Build and sign it:
   ```sh
   PREEN_MOBILE_VERSION=0.6.1 scripts/build-mobile.sh
   scripts/release-ipa.sh --ios-only
   ```
3. Create the release **without** making it the latest one: the website's download button
   follows the latest release and expects a disk image there.
   ```sh
   gh release create ios-v0.6.1 Preen-iOS-0.6.1.ipa --title "Preen for iPhone 0.6.1" --latest=false
   ```
4. Commit `site/source.json` and push it after the release exists.

A Mac with an older copy leaves the newer Preen on the phone alone. If that one has to be
installed again, the Mac downloads the published file and checks it the same way.

`site/source.json` is an AltStore source as well: once it is published, people without a Mac
can add `https://getpreen.app/source.json` to another sideloading tool for the first
install. The signature is in the extra field `edSignature`, which other tools ignore. Its
public key is in `Preen/Services/PhoneAppFeed.swift` and is the one below.

## In-app updates (Sparkle)

Preen updates itself with [Sparkle](https://sparkle-project.org). It reads the appcast at
`https://gorlev.github.io/Preen/appcast.xml` (`SUFeedURL`), which is `site/appcast.xml`
deployed with the website.

The website's own address is `https://getpreen.app/`. Released copies still ask at
`gorlev.github.io/Preen`, which GitHub redirects there, so the domain has to stay registered
and connected in the repository's Pages settings: without it no copy finds updates.

Preen is ad-hoc signed and not notarized. Sparkle accepts an update when either its EdDSA
signature matches the public key in the installed app (`SUPublicEDKey`) or both apps carry
the same Apple code signing identity. An ad-hoc signature is different for every build,
so for Preen the EdDSA signature is what makes an update trusted. No Apple Developer
account is needed.

### The signing key

The key pair was created once with Sparkle's `generate_keys` tool:

```sh
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account preen
```

- The **public key** is `SUPublicEDKey` in `project.yml`. It is not secret.
- The **private key** is stored only in the login Keychain of the release Mac, as a
  password item named `https://sparkle-project.org` with the account `preen` (shown in
  Keychain Access as "Private key for signing Sparkle updates"). It is never committed.
- **Back it up.** If the private key is lost, installed copies of Preen can no longer
  accept updates and every user has to download the next version by hand. Export it to a
  file kept in a safe place, outside the repository:
  ```sh
  build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account preen -x preen-sparkle-key.txt
  ```
  and restore it on another Mac with `generate_keys --account preen -f preen-sparkle-key.txt`.
- `generate_keys --account preen -p` prints the public key of the key in the Keychain.

The tools come with the Sparkle package and are available after any build in
`<derived data>/SourcePackages/artifacts/sparkle/Sparkle/bin`; `scripts/build-dmg.sh`
uses `build/` as its derived data folder.

### What release-appcast.sh does

1. Mounts the disk image, checks the app's code signature and reads its version, build
   number, minimum macOS version and `SUPublicEDKey`.
2. Stops if `SUPublicEDKey` differs from the key in the Keychain, so an update that no
   installed copy could accept is never published.
3. Runs `sign_update --account preen` on the disk image, which prints the EdDSA signature
   and length.
4. Adds an `<item>` below the "Releases, newest first" comment in `site/appcast.xml`, with
   the changelog section for the version as Markdown release notes and the download URL
   `https://github.com/gorlev/Preen/releases/download/vx.y.z/Preen-x.y.z.dmg`.

Sparkle compares `CFBundleVersion` (`sparkle:version`), so `CURRENT_PROJECT_VERSION` must
grow with every release. To add an entry by hand, run `sign_update` yourself and copy an
existing `<item>`; check the result with `xmllint --noout site/appcast.xml`.

Version 0.2.0 has no entry: it was released before Preen included Sparkle, so no
installed copy could use one. The first appcast entry is the first release after 0.2.0.
