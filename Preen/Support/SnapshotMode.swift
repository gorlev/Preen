// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// Debug-only launch mode that opens the window on sample data with a given
/// page, selection and appearance, so every screen can be reviewed in light
/// and dark without touching the user's real library, sources or devices.
///
///     PREEN_SNAPSHOT=library|allApps|source|certificates|devices|
///                    install|installAdvanced|addSource|importCertificate|addDevice|guide|settings|deviceLog|licenses|
///                    backup|restore|restoreSummary
///     PREEN_APPEARANCE=light|dark
///     PREEN_SNAPSHOT_IPA=<url>   (optional: a real .ipa for the install page,
///                                 to see the platform read from it)
enum SnapshotMode {
    static var page: String? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["PREEN_SNAPSHOT"]
        #else
        return nil
        #endif
    }

    static var isActive: Bool { page != nil }

    @MainActor
    static func applyAppearance() {
        NSApp.activate(ignoringOtherApps: true)
        switch ProcessInfo.processInfo.environment["PREEN_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
    }

    /// Points the router at the requested page and selects its first item.
    @MainActor
    static func configure(_ router: AppRouter, model: AppModel, openWindow: OpenWindowAction,
                          openSettings: () -> Void) {
        applyAppearance()
        guard let page else { return }
        Task {
            await model.findUpdates()
            // Show an app with an update when asked to (review of the update UI).
            if ProcessInfo.processInfo.environment["PREEN_SELECT_UPDATE"] == "1",
               let id = model.availableUpdates.keys.first {
                router.librarySelection = id
            }
        }
        router.librarySelection = model.library.first?.id
        router.signingSelection = model.isSignedInWithAppleID
            ? .appleAccount : model.certificates.first.map { .certificate($0.id) }
        router.deviceSelection = model.devices.first?.udid
        if let source = model.sources.first, let app = source.apps.first {
            router.storeSelection = StoreAppKey(sourceURL: source.sourceURL,
                                                bundleIdentifier: app.bundleIdentifier)
        }
        switch page {
        case "allApps": router.sidebar = .allApps
        case "source": router.sidebar = model.sources.first.map { .source($0.sourceURL) }
        case "certificates": router.sidebar = .certificates
        case "devices": router.sidebar = .devices
        case "install", "installAdvanced":
            router.sidebar = .allApps
            if let source = model.sources.first, var app = source.apps.first {
                if let raw = ProcessInfo.processInfo.environment["PREEN_SNAPSHOT_IPA"],
                   let url = URL(string: raw), !app.versions.isEmpty {
                    app.versions[0].downloadURL = url
                }
                router.sheet = .install(.store(app, sourceName: source.name))
            }
        case "addSource": router.sheet = .addSource
        case "importCertificate": router.sheet = .importCertificate
        case "addDevice": router.sheet = .addDevice
        case "appleSignIn": router.sheet = .appleSignIn
        case "backup": router.sheet = .backup
        case "restore": router.sheet = .restore(nil)
        case "restoreSummary": router.sheet = .restore(MockData.backupManifest)
        case "guide": openWindow(id: GuideWindow.id)
        case "settings": openSettings()
        case "deviceLog": openWindow(id: DeviceLogWindow.id)
        case "licenses": openWindow(id: LicensesWindow.id)
        default: router.sidebar = .library
        }
    }
}
