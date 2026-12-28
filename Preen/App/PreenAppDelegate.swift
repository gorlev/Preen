// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Starts Preen's background work with the app rather than with its window,
/// keeps it running from the menu bar after the window closes, and provides
/// Finder's "Preen ile Kur" service.
final class PreenAppDelegate: NSObject, NSApplicationDelegate {
    private let serviceProvider = IPAServiceProvider()
    private var startedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !SnapshotMode.isActive else { return }
        Notifier.shared.onOpen = { topic, subject in Self.open(topic, subject: subject) }
        Notifier.shared.activate()
        startedAtLogin = Self.isLoginLaunch && AutoRefreshSettings.showsMenuBarExtra
        guard startedAtLogin else { return }
        if DockVisibility.current != .always { NSApp.setActivationPolicy(.accessory) }
        // Windows left open at shutdown would come back after launching. This
        // lasts for this run only: the argument domain is never saved.
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["ApplePersistenceIgnoreState"] = true
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = serviceProvider
        guard !SnapshotMode.isActive else { return }
        if startedAtLogin {
            // Opened by macOS at login, not by the user: stay in the menu bar.
            NSApp.windows.filter { $0.styleMask.contains(.titled) }.forEach { $0.close() }
        }
        MenuBarController.shared.start()
        DockPresence.shared.start()
        _ = AppUpdater.shared
        Task { await AppModel.shared.start() }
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

    /// True when macOS started Preen as a login item.
    private static var isLoginLaunch: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PREEN_LOGIN_LAUNCH"] == "1" { return true }
        #endif
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Shows what a clicked notification was about.
    @MainActor
    private static func open(_ topic: Notifier.Topic, subject: String?) {
        let router = AppRouter.shared
        switch topic {
        case .preenUpdate:
            AppUpdater.shared.checkForUpdates()
            return
        case .appUpdates, .refresh:
            router.showLibrary(selecting: subject.flatMap(UUID.init(uuidString:)))
        case .phoneUpdate:
            router.deviceSelection = subject
            router.show(.devices)
        case .appleCode:
            break  // The window presents the code sheet itself.
        }
        MainWindow.open()
    }
}

/// Opens the main window from code that has no SwiftUI environment.
@MainActor
enum MainWindow {
    static let id = "main"

    /// Goes through Preen's own link, because SwiftUI recreates a closed
    /// window for a link but offers no other way to do that from here.
    static func open() {
        guard let url = URL(string: "preen://library") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: configuration)
    }
}
