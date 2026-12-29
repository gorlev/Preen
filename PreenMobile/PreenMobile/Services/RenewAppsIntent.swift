// SPDX-License-Identifier: GPL-3.0-or-later
import AppIntents

/// "Uygulamaları Yenile" in Shortcuts, which can also run it every few days.
/// Opens Preen: iOS lets it reach this phone's services only in front.
struct RenewAppsIntent: AppIntent {
    static let title: LocalizedStringResource = "Uygulamaları Yenile"
    static let description = IntentDescription("Preen'i açar ve bu iPhone'da yenilenebilen bütün uygulamaların süresini uzatır. Wi-Fi gerekir.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let model = QuickActions.model else { return .result() }
        // The list shows the progress.
        model.route = .apps
        try await model.renewWhenReady()
        return .result()
    }
}

struct PreenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RenewAppsIntent(),
                    phrases: ["\(.applicationName) ile uygulamaları yenile", "\(.applicationName) uygulamalarını yenile"],
                    shortTitle: "Uygulamaları Yenile", systemImageName: "arrow.clockwise")
    }
}
