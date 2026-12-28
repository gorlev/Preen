// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// When Preen has a Dock icon. Preen mostly works from the menu bar; an icon
/// that stays in the Dock invites people to quit it, which also stops update
/// checks and automatic refresh.
enum DockVisibility: String, CaseIterable {
    /// Like any app while a window is open, menu bar only after that.
    case whileWindowOpen
    case always
    case never

    static let key = "preen.dockVisibility"

    static var current: DockVisibility {
        UserDefaults.standard.string(forKey: key).flatMap(DockVisibility.init(rawValue:)) ?? .whileWindowOpen
    }

    /// Without the menu bar extra the Dock is the only way back to Preen, so
    /// it then always keeps its icon.
    func policy(showsMenuBarExtra: Bool, hasOpenWindow: Bool) -> NSApplication.ActivationPolicy {
        guard showsMenuBarExtra else { return .regular }
        switch self {
        case .always: return .regular
        case .never: return .accessory
        case .whileWindowOpen: return hasOpenWindow ? .regular : .accessory
        }
    }
}

/// Keeps the Dock icon in step with the open windows and the setting.
@MainActor
final class DockPresence {
    static let shared = DockPresence()

    private var observers: [NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification,
            NSWindow.didChangeOcclusionStateNotification, NSApplication.didUnhideNotification,
            UserDefaults.didChangeNotification
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // A closing window still counts as visible until this pass ends.
                DispatchQueue.main.async { MainActor.assumeIsolated { DockPresence.shared.update() } }
            }
        }
        update()
    }

    func update() {
        // Hiding Preen (⌘H) also hides its windows; dropping the Dock icon
        // then would leave no way to show them again.
        guard !NSApp.isHidden else { return }
        let hasOpenWindow = NSApp.windows.contains(where: Self.isAppWindow)
        let policy = DockVisibility.current.policy(
            showsMenuBarExtra: AutoRefreshSettings.showsMenuBarExtra, hasOpenWindow: hasOpenWindow)
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Changing the policy takes the focus away from an open window.
        if hasOpenWindow { NSApp.activate(ignoringOtherApps: true) }
    }

    /// A window people would call open: not the menu bar panel, a popover or
    /// a sheet. Minimized windows count, since they live in the Dock.
    private static func isAppWindow(_ window: NSWindow) -> Bool {
        (window.isVisible || window.isMiniaturized)
            && window.styleMask.contains(.titled) && !(window is NSPanel) && window.sheetParent == nil
    }
}
