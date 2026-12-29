// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// A row in the main window's sidebar.
enum SidebarItem: Hashable {
    case library
    case allApps
    case source(URL)
    /// A tweak repository.
    case tweaks(URL)
    case certificates
    case devices

    /// Stable text form used to restore the selection on relaunch.
    var storageValue: String {
        switch self {
        case .library: return "library"
        case .allApps: return "allApps"
        case .source(let url): return "source:" + url.absoluteString
        case .tweaks(let url): return "tweaks:" + url.absoluteString
        case .certificates: return "certificates"
        case .devices: return "devices"
        }
    }

    init?(storageValue: String) {
        switch storageValue {
        case "library": self = .library
        case "allApps": self = .allApps
        case "certificates": self = .certificates
        case "devices": self = .devices
        default:
            if storageValue.hasPrefix("tweaks:"),
               let url = URL(string: String(storageValue.dropFirst("tweaks:".count))) {
                self = .tweaks(url)
                return
            }
            guard storageValue.hasPrefix("source:"),
                  let url = URL(string: String(storageValue.dropFirst("source:".count))) else { return nil }
            self = .source(url)
        }
    }

    var isStorePage: Bool {
        switch self {
        case .allApps, .source, .tweaks: return true
        default: return false
        }
    }
}

/// Identifies a store app across source refreshes (store app ids are
/// regenerated each time a source is loaded).
/// A source may list several apps under one bundle id (a tweak with and
/// without plugins, say), so the name tells them apart.
struct StoreAppKey: Hashable {
    let sourceURL: URL
    let bundleIdentifier: String
    let name: String

    init(source: Source, app: StoreApp) {
        sourceURL = source.sourceURL
        bundleIdentifier = app.bundleIdentifier
        name = app.name
    }

    func matches(_ app: StoreApp) -> Bool {
        app.bundleIdentifier == bundleIdentifier && app.name == name
    }
}

/// A row on the Signing page: the Apple account or an imported certificate.
enum SigningSelection: Hashable {
    case appleAccount
    case certificate(SigningCertificate.ID)
}

/// A sheet shown over the main window.
enum MainSheet: Identifiable {
    case welcome
    case addSource
    case importCertificate
    case addDevice
    case appleSignIn
    case install(InstallTarget)
    /// Preen for this iPhone.
    case phoneClient(Device)
    case addTweak(TweakPackage, TweakRepo)
    case backup
    /// A manifest is passed only by snapshot mode, to show the summary step.
    case restore(BackupManifest?)

    var id: String {
        switch self {
        case .welcome: return "welcome"
        case .addSource: return "addSource"
        case .importCertificate: return "importCertificate"
        case .addDevice: return "addDevice"
        case .appleSignIn: return "appleSignIn"
        case .install(let target): return "install-\(target.id)"
        case .phoneClient(let device): return "phoneClient-\(device.udid)"
        case .addTweak(let tweak, _): return "addTweak-\(tweak.id)"
        case .backup: return "backup"
        case .restore: return "restore"
        }
    }
}

/// Window-level UI state shared by the main window and the menu bar commands.
@Observable
@MainActor
final class AppRouter {
    /// Shared by the windows, the menu bar extra and notification clicks.
    static let shared = AppRouter()

    var sidebar: SidebarItem? = .library
    var librarySelection: LibraryApp.ID?
    var storeSelection: StoreAppKey?
    var tweakSelection: TweakKey?
    var signingSelection: SigningSelection?
    /// Devices are keyed by UDID because device ids change on every scan.
    var deviceSelection: String?
    var sheet: MainSheet?
    var isImportingIPA = false
    /// The Activity popover; also opened from the Window menu.
    var isShowingActivity = false
    var searchText = ""
    /// Signing mode the next install sheet starts with (set by "Update…" so
    /// the update uses the same method as the installed copy).
    var preferredSigningMode: SigningMode?
    /// Tweak packages the next install sheet starts with.
    var pendingInjections: [URL] = []
    /// What "Update All" or "Refresh All" could not start; RootView shows it.
    var batchReport: BatchReport?

    /// The Activity list already shows what started, so only a report with
    /// something left out needs words.
    func show(_ report: BatchReport) {
        if !report.skipped.isEmpty || report.queued == 0 { batchReport = report }
    }

    /// The page of the last session is restored once, by the first window.
    /// Later windows, and one opened to show something, keep `sidebar`.
    private var hasPage = false

    func show(_ item: SidebarItem) {
        hasPage = true
        sidebar = item
    }

    func restoreSidebar(_ stored: SidebarItem?) {
        guard !hasPage else { return }
        hasPage = true
        if let stored { sidebar = stored }
    }

    func showLibrary(selecting id: LibraryApp.ID?) {
        show(.library)
        if let id { librarySelection = id }
    }

    func present(_ sheet: MainSheet) {
        self.sheet = sheet
    }

    /// Opens the install sheet for a newer version of a Library app, with the
    /// device and signing method of its last install already chosen.
    func presentUpdate(_ update: AvailableUpdate, for app: LibraryApp, model: AppModel) {
        if let record = model.records(for: app).first {
            UserDefaults.standard.set(record.deviceUDID, forKey: "preen.lastDeviceUDID")
            preferredSigningMode = record.mode == .keepSignature ? nil : record.mode
        }
        present(.install(.store(update.app, sourceName: update.sourceName)))
    }

    func importIPA() {
        sidebar = .library
        isImportingIPA = true
    }

    /// Refreshes whatever the current page shows.
    func refresh(_ model: AppModel) async {
        switch sidebar ?? .library {
        case .devices:
            await model.refreshDevices()
            // Also list the selected device's apps again, once they were listed.
            if let device = model.devices.first(where: { $0.udid == deviceSelection && $0.isConnected }),
               model.appList(for: device)?.loadedAt != nil {
                await model.loadInstalledApps(for: device)
            }
        case .allApps, .source: await model.refreshSources()
        case .tweaks: await model.refreshTweakRepos()
        default: break
        }
    }
}

/// Menu bar commands. Every toolbar button has one here too.
struct PreenCommands: Commands {
    let router: AppRouter
    let model: AppModel
    let updater: AppUpdater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        let _ = SettingsWindow.action = openSettings
        CommandGroup(after: .appInfo) {
            Button("Preen Güncellemelerini Denetle…") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        }

        CommandGroup(replacing: .newItem) {
            Button("Kaynak Ekle…") { router.present(.addSource) }
                .keyboardShortcut("n")
            Button("Cihaz Ekle…") { router.present(.addDevice) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("IPA İçe Aktar…") { router.importIPA() }
                .keyboardShortcut("o")
            Button("Sertifika İçe Aktar…") { router.present(.importCertificate) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Apple ID ile Giriş Yap…") { router.present(.appleSignIn) }
            Divider()
            Button("İndirilenler Klasörünü Göster") {
                NSWorkspace.shared.open(DownloadManager.downloadsDirectory())
            }
            Divider()
            Button("Yedekle…") { router.present(.backup) }
            Button("Yedeği Geri Yükle…") { router.present(.restore(nil)) }
        }

        CommandGroup(after: .sidebar) {
            Divider()
            Button("Kütüphane") { router.show(.library) }
                .keyboardShortcut("1")
            Button("Tüm Uygulamalar") { router.show(.allApps) }
                .keyboardShortcut("2")
            Button("İmzalama") { router.show(.certificates) }
                .keyboardShortcut("3")
            Button("Cihazlar") { router.show(.devices) }
                .keyboardShortcut("4")
            Divider()
            Button("Yenile") { Task { await router.refresh(model) } }
                .keyboardShortcut("r")
                .disabled(!(router.sidebar?.isStorePage ?? false) && router.sidebar != .devices)
            // Sources only; updates of Preen itself are in the app menu.
            Button("Uygulama Güncellemelerini Denetle") { Task { await model.checkForUpdatesNow() } }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Tüm Uygulamaları Güncelle") { router.show(model.updateAll()) }
                .disabled(model.updateCount == 0)
            Button("Tüm İmzaları Yenile") { router.show(model.refreshAll()) }
                .disabled(model.upcomingRefreshes.isEmpty)
        }

        CommandGroup(after: .windowList) {
            Button("Cihaz Günlüğü") { openWindow(id: DeviceLogWindow.id) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            // The toolbar button only exists while there are jobs.
            Button("Etkinliği Göster") { router.isShowingActivity = true }
                .disabled(model.jobs.isEmpty)
        }

        CommandGroup(replacing: .help) {
            Button("İmzalama Rehberi") { openWindow(id: GuideWindow.id) }
            Button("Tanılama Bilgisini Dışa Aktar…") { Task { await Diagnostics.export(model) } }
            Divider()
            Button("Üçüncü Taraf Lisansları") { openWindow(id: LicensesWindow.id) }
        }
    }
}
