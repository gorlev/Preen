# Releasing

Preen uses [Semantic Versioning](https://semver.org): `MAJOR.MINOR.PATCH`. While the major
version is 0, a minor version may contain breaking changes.

## Checklist

1. **Update the version** in `project.yml`:
   - `MARKETING_VERSION` — the user-visible version, for example `0.3.0`
   - `CURRENT_PROJECT_VERSION` — the build number; increase it by one for every release
2. **Update the changelog**: move the entries under `Unreleased` in `CHANGELOG.md` into a
   new section `## [x.y.z] - YYYY-MM-DD`, and update the comparison links at the bottom.
3. **Update the version badge** in `README.md`.
4. **Build and test**:
   ```sh
   (cd Preen/Vendor/preen-idevice && cargo test --release && cargo clippy --release)
   xcodegen generate
   xcodebuild -project Preen.xcodeproj -scheme Preen -configuration Release build
   ```
   Install the build and check signing with an Apple ID and with a certificate, an install
   over USB, and the main screens in light and dark appearance.
5. **Commit**: `Release x.y.z`.
6. **Tag**: `git tag -a vx.y.z -m "Preen x.y.z"`.
7. **Build the disk image**: `scripts/build-dmg.sh` produces `Preen-x.y.z.dmg`.
8. **Publish**: push the commit and the tag, then create a GitHub release for the tag
   with the changelog section as notes and the disk image attached.
