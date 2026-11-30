# Development notes

## Layout

- `Preen/Services`, `Preen/Models`: sources, downloads, certificates, signing
  (`Vendor/ZsignBridge.mm`) and the device backend (`DeviceService.swift`, which
  calls the Rust crate in `Vendor/preen-idevice`).
- `Preen/Views`: the main window (`RootView.swift`, `Navigation.swift`), one file
  per sidebar page (list + detail), the sheets, Settings and the Signing Guide.
  The design rules the views follow are in [DESIGN.md](DESIGN.md).
- `Services/AppUpdater.swift`: updates of Preen itself through Sparkle, the only
  Swift package dependency (pinned in `project.yml`; Xcode fetches it on the first
  build). Not to be confused with `UpdateChecker.swift`, which finds new versions of
  Library apps in sources. Snapshot mode never starts the updater. Releasing an
  update is described in [RELEASING.md](RELEASING.md).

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
`addSource`, `importCertificate`, `addDevice`, `guide`, `settings`. Capture the
window with `screencapture -l <window id>`. Release builds ignore these variables.
