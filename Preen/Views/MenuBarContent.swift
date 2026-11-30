// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// The menu bar extra: what renews next, a manual check, and a way back to
/// the window. It keeps Preen running in the background so installs can be
/// renewed before they expire.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let updates = model.library.compactMap { app in model.update(for: app).map { (app, $0) } }
        if !updates.isEmpty {
            Section("Güncellemeler") {
                ForEach(updates, id: \.0.id) { app, update in
                    Button(String(localized: "\(app.name): \(app.version) → \(update.version.version)")) {
                        router.sidebar = .library
                        router.librarySelection = app.id
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
            Divider()
        }
        let upcoming = Array(model.upcomingRefreshes.prefix(6))
        if upcoming.isEmpty {
            Text("Yenilenecek kurulum yok")
        } else {
            Section("Yenilenecek Kurulumlar") {
                ForEach(upcoming) { record in
                    Text(verbatim: "\(record.appName) · \(record.deviceName) · \(expiryText(record))")
                }
            }
        }
        if model.activeJobCount > 0 {
            Text("\(model.activeJobCount) iş sürüyor")
        }
        Divider()
        Button("Şimdi Denetle") {
            Task {
                await model.refreshDueInstalls()
                await model.checkForUpdatesNow()
            }
        }
        Divider()
        Button("Preen'i Aç") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink { Text("Ayarlar…") }
        Divider()
        Button("Preen'den Çık") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func expiryText(_ record: InstallRecord) -> String {
        guard let expiry = record.expiresAt else { return "" }
        if expiry < Date() { return String(localized: "süresi doldu") }
        return expiry.formatted(.relative(presentation: .named))
    }
}

/// Keeps Preen running after its window closes while the menu bar extra is
/// on, so background refresh keeps working, and provides Finder's
/// "Preen ile Kur" service.
final class PreenAppDelegate: NSObject, NSApplicationDelegate {
    private let serviceProvider = IPAServiceProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = serviceProvider
    }

    /// SwiftUI hands the first URL of an "open" event to the window's
    /// onOpenURL (reopening the window if it was closed) and passes only the
    /// remaining ones here. Queueing these too makes several files opened
    /// together all arrive; links never get here, as each comes on its own.
    func application(_ application: NSApplication, open urls: [URL]) {
        IncomingFiles.shared.receive(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AutoRefreshSettings.showsMenuBarExtra
    }
}
