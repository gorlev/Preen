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
