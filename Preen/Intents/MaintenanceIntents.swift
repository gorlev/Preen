// SPDX-License-Identifier: GPL-3.0-or-later
import AppIntents
import Foundation

/// "Uygulama Güncellemelerini Denetle": reloads the sources and lists the
/// newer versions of Library apps, like View > Check for Updates.
struct CheckForUpdatesIntent: AppIntent {
    static let title: LocalizedStringResource = "Uygulama Güncellemelerini Denetle"
    static let description = IntentDescription("Kaynakları yeniler ve kütüphanedeki uygulamaların yeni sürümlerini metin olarak verir. Güncellemeler kurulmaz.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard UpdateSettings.isEnabled else { throw PreenIntentError.updatesDisabled }
        let model = AppModel.shared
        await model.checkForUpdatesNow()
        let lines = model.library.compactMap { app -> String? in
            guard let update = model.update(for: app) else { return nil }
            return String(localized: "\(app.name): \(update.installedVersion ?? app.version) → \(update.version.version)")
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let text = lines.isEmpty ? String(localized: "Güncelleme yok.") : lines.joined(separator: "\n")
        return .result(value: text, dialog: IntentDialog("\(text)"))
    }
}

/// "Süresi Dolanları Yenile": runs the automatic refresh check now, like
/// "Şimdi Denetle" in the menu bar extra.
struct RefreshExpiringIntent: AppIntent {
    static let title: LocalizedStringResource = "Süresi Dolanları Yenile"
    static let description = IntentDescription("Süresi dolmak üzere olan kurulumları hemen denetler ve bağlı cihazlarda yeniden imzalanıp kurulmalarını sıraya alır. Sıraya alınan yenileme sayısını verir.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        guard AutoRefreshSettings.isEnabled else { throw PreenIntentError.autoRefreshDisabled }
        let model = AppModel.shared
        let before = Set(model.jobs.map(\.id))
        // A device that just connected queues its own refreshes; count those too.
        await model.refreshDevices(showIndicator: false)
        await model.refreshDueInstalls()
        let queued = model.jobs.filter { !before.contains($0.id) && $0.isAutomatic }.count
        return .result(value: queued, dialog: "\(queued) yenileme sıraya alındı.")
    }
}
