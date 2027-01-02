// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// Debug-only launch mode that opens the window on sample data with a given
/// page, selection and appearance, so every screen can be reviewed in light
/// and dark without touching the user's real library, sources or devices.
///
///     PREEN_SNAPSHOT=library|allApps|source|certificates|devices|
///                    install|installAdvanced|installCopy|addSource|importCertificate|addDevice|guide|settings|deviceLog|licenses|
///                    tweaks|addTweak|installTweak|backup|restore|restoreSummary|settingsRefresh|menuBar|appData|
///                    phoneClient|phoneClientCable|phoneClientInstalled|phoneClientUpdate|welcome|
///                    appleSignIn|appleSignInRefused|activity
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

    /// A stand-in for the download, so the sheet can be reviewed offline. The
    /// sample tweak is for another app than the first one in the Library.
    static func preparedTweak(for tweak: TweakPackage, in repo: TweakRepo) -> PreparedTweak? {
        guard isActive else { return nil }
        let plan = TweakPlan.make(for: tweak, in: repo)
        return PreparedTweak(files: plan.packages.map { URL(fileURLWithPath: "/tmp/\($0.identifier)_\($0.version).deb") },
                             plan: plan,
                             targets: TweakTargets(bundleIdentifiers: [page == "installTweak" ? "com.example.pixelarcade" : "com.example.player"]))
    }

    /// The menu bar panel in a window of its own: the real one closes as soon
    /// as another app is used, so it cannot be captured.
    @MainActor
    private static func showMenuBarPanel(_ router: AppRouter, model: AppModel) {
        #if DEBUG
        AppUpdater.shared.showSampleUpdate("9.9.9")
        let panel = MenuBarPanel()
            .environment(model).environment(router).environment(AppUpdater.shared)
        let window = NSWindow(contentViewController: NSHostingController(rootView: panel))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        #endif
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
            router.storeSelection = StoreAppKey(source: source, app: app)
        }
        switch page {
        case "allApps": router.sidebar = .allApps
        case "source": router.sidebar = model.sources.first.map { .source($0.sourceURL) }
        case "certificates": router.sidebar = .certificates
        case "devices", "appData": router.sidebar = .devices
        case "phoneClient", "phoneClientCable":
            router.sidebar = .devices
            if let phone = model.devices.first { router.sheet = .phoneClient(phone) }
        case "phoneClientInstalled", "phoneClientUpdate":
            router.sidebar = .devices
            if let phone = model.devices.first {
                MockData.addPhoneClient(to: model, on: phone)
                if page == "phoneClientUpdate" { router.sheet = .phoneClient(phone) }
            }
        case "install", "installAdvanced":
            router.sidebar = .allApps
            if let source = model.sources.first, var app = source.apps.first {
                if let raw = ProcessInfo.processInfo.environment["PREEN_SNAPSHOT_IPA"],
                   let url = URL(string: raw), !app.versions.isEmpty {
                    app.versions[0].downloadURL = url
                }
                router.sheet = .install(.store(app, sourceName: source.name))
            }
        case "installCopy":
            // On the first sample device, with the signed-in account.
            router.sidebar = .allApps
            router.preferredSigningMode = .appleID
            for source in model.sources {
                guard let app = source.apps.first(where: { $0.bundleIdentifier == "com.example.workbench" }) else { continue }
                router.sheet = .install(.store(app, sourceName: source.name))
            }
        case "welcome": router.sheet = .welcome
        case "addSource": router.sheet = .addSource
        case "tweaks", "addTweak", "installTweak":
            guard let repo = model.tweakRepos.first, let tweak = repo.tweaks.first else { break }
            router.sidebar = .tweaks(repo.url)
            router.tweakSelection = TweakKey(repoURL: repo.url, identifier: tweak.identifier)
            if page != "tweaks" { router.sheet = .addTweak(tweak, repo) }
        case "importCertificate": router.sheet = .importCertificate
        case "addDevice": router.sheet = .addDevice
        case "appleSignIn": router.sheet = .appleSignIn
        case "appleSignInRefused":
            model.appleEmail = "user@example.com"
            model.appleLoginState = .failed(MockData.refusedSignIn)
            router.sheet = .appleSignIn
        case "activity":
            model.jobs = MockData.failedJobs
            // The popover needs its button in the toolbar first.
            Task {
                try? await Task.sleep(for: .seconds(1))
                router.isShowingActivity = true
            }
        case "backup": router.sheet = .backup
        case "restore": router.sheet = .restore(nil)
        case "restoreSummary": router.sheet = .restore(MockData.backupManifest)
        case "guide": openWindow(id: GuideWindow.id)
        case "settings", "settingsRefresh": openSettings()
        case "menuBar": showMenuBarPanel(router, model: model)
        case "deviceLog": openWindow(id: DeviceLogWindow.id)
        case "licenses": openWindow(id: LicensesWindow.id)
        default: router.sidebar = .library
        }
    }
}
