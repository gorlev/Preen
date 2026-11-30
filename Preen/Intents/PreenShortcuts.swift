// SPDX-License-Identifier: GPL-3.0-or-later
import AppIntents

/// Ready-made shortcuts that appear in the Shortcuts app and Spotlight
/// without any setup. English phrases are in en.lproj/AppShortcuts.strings.
struct PreenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: InstallIPAIntent(),
                    phrases: ["\(.applicationName) ile IPA kur",
                              "\(.applicationName) ile uygulama kur"],
                    shortTitle: "IPA Kur",
                    systemImageName: "arrow.down.app")
        AppShortcut(intent: CheckForUpdatesIntent(),
                    phrases: ["\(.applicationName) ile güncellemeleri denetle",
                              "\(.applicationName) ile uygulama güncellemelerini denetle"],
                    shortTitle: "Güncellemeleri Denetle",
                    systemImageName: "arrow.down.circle")
        AppShortcut(intent: RefreshExpiringIntent(),
                    phrases: ["\(.applicationName) ile süresi dolanları yenile",
                              "\(.applicationName) kurulumlarını yenile"],
                    shortTitle: "Süresi Dolanları Yenile",
                    systemImageName: "clock.arrow.circlepath")
        AppShortcut(intent: LibraryAppsIntent(),
                    phrases: ["\(.applicationName) kütüphanesindeki uygulamalar",
                              "\(.applicationName) kütüphanesini göster"],
                    shortTitle: "Kütüphane",
                    systemImageName: "books.vertical")
    }
}
