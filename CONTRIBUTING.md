# Contributing to Preen

Thanks for your interest in improving Preen. This guide explains how to report problems
and send changes.

## Reporting bugs

Open an issue with the **Bug report** template and include:

- The file from **Help → Export Diagnostics…** (versions, settings and recent messages
  without your Apple ID, names, full UDIDs or tokens; read it before you attach it)
- Preen version (Settings → About) and macOS version
- Device model and iOS/iPadOS/tvOS version
- Signing path (Apple ID or own certificate) and whether the account is free or paid
- What you did, what you expected and what happened
- The relevant lines from **Window → Device Log**, if the problem is on the device

Never post your Apple ID password, two-factor codes, `.p12` files, provisioning profiles
or device UDIDs in an issue.

## Suggesting features

Open an issue with the **Feature request** template. Preen aims to stay simple: describe
the problem you want solved, not only the solution.

## Development setup

See [Building from source](README.md#building-from-source) and
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). In short:

```sh
brew install xcodegen openssl@3 rust
xcodegen generate
open Preen.xcodeproj
```

## Pull requests

1. Fork the repository and create a branch from `main`.
2. Keep each pull request focused on one change.
3. Follow the existing code style. Swift code uses SwiftUI and the macOS design rules in
   [docs/DESIGN.md](docs/DESIGN.md); Rust code must pass `cargo clippy` without warnings.
4. Every user-facing string is written in Turkish (the development language) and needs an
   English entry in `Preen/Resources/en.lproj/Localizable.strings`; counts go in
   `Localizable.stringsdict`.
5. Build the app and, for UI changes, check the affected screens in light and dark
   appearance (the screenshot mode in docs/DEVELOPMENT.md helps).
6. Run the unit tests and `scripts/check.sh` before opening the pull request, and add
   tests for logic you change (see [Tests](docs/DEVELOPMENT.md#tests)).
7. Add a line to the `Unreleased` section of [CHANGELOG.md](CHANGELOG.md).
8. Write commit messages in English, in the imperative mood ("Add …", "Fix …").

By contributing, you agree that your contributions are licensed under the
[GNU General Public License v3.0](LICENSE).
