// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Observation
import SwiftUI

/// Preen's menu bar icon: the swan with the number of waiting updates. A
/// click opens `MenuBarPanel`; a right click opens a short menu.
///
/// This is AppKit rather than SwiftUI's MenuBarExtra because that one's panel
/// does not open for VoiceOver's press action, has no right-click menu, and
/// cannot be closed when a button in it opens a window.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    static let shared = MenuBarController()

    private let model = AppModel.shared
    private let updater = AppUpdater.shared
    private var item: NSStatusItem?
    private var popover: NSPopover?
    private var visibility: NSKeyValueObservation?
    private var defaultsObserver: NSObjectProtocol?
    private var eventMonitors: [Any] = []

    func start() {
        guard defaultsObserver == nil else { return }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { MenuBarController.shared.applySetting() } }
        }
        applySetting()
    }

    // MARK: Icon

    private func applySetting() {
        let shows = AutoRefreshSettings.showsMenuBarExtra
        guard shows != (item != nil) else { return }
        if shows { insert() } else { remove() }
    }

    private func insert() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Dragging the icon out of the menu bar (⌘-drag) turns the setting off.
        item.behavior = .removalAllowed
        item.isVisible = true
        visibility = item.observe(\.isVisible, options: [.new]) { _, change in
            guard change.newValue == false else { return }
            UserDefaults.standard.set(false, forKey: AutoRefreshSettings.menuBarKey)
        }
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageLeading
        self.item = item
        updateIcon()
    }

    private func remove() {
        close()
        visibility = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    /// Draws the icon and draws it again when something it shows changes.
    private func updateIcon() {
        guard let button = item?.button else { return }
        let (count, isWorking) = withObservationTracking {
            (model.updateCount + (updater.availableVersion == nil ? 0 : 1), model.activeJobCount > 0)
        } onChange: {
            DispatchQueue.main.async { MainActor.assumeIsolated { MenuBarController.shared.updateIcon() } }
        }
        let image = isWorking
            ? NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            : NSImage(named: "MenuBarSwan")
        image?.isTemplate = true
        button.image = image
        button.title = count > 0 ? " \(count)" : ""
        button.setAccessibilityLabel("Preen")
        button.setAccessibilityValue(count > 0 ? String(localized: "\(count) güncelleme var") : nil)
    }

    // MARK: Clicks

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            close()
            showMenu()
        } else if popover?.isShown == true {
            close()
        } else {
            open()
        }
    }

    private func open() {
        guard let button = item?.button else { return }
        let panel = MenuBarPanel(close: { [weak self] in self?.close() })
            .environment(model).environment(AppRouter.shared).environment(updater)
        let content = NSHostingController(rootView: panel)
        content.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.contentViewController = content
        // A transient popover closes on the mouse-down over the icon, and the
        // click would then open it again; `watchForDismissal` closes it instead.
        popover.behavior = .applicationDefined
        popover.delegate = self
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        self.popover = popover
        // Preen is not activated, which would also raise its other windows.
        content.view.window?.makeKey()
        watchForDismissal(panel: content.view.window, icon: button.window)
    }

    /// Closes the panel on a click anywhere else and on Escape.
    private func watchForDismissal(panel: NSWindow?, icon: NSWindow?) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        let inPreen = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            let isEscape = event.type == .keyDown && event.keyCode == 53
            let isOutside = event.type != .keyDown && event.window !== panel && event.window !== icon
            guard isEscape || isOutside else { return event }
            MainActor.assumeIsolated { self?.close() }
            return isEscape ? nil : event
        }
        eventMonitors = [elsewhere, inPreen].compactMap { $0 }
    }

    private func close() {
        popover?.close()
    }

    func popoverDidClose(_ notification: Notification) {
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors = []
        popover = nil
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Preen'i Aç"), action: #selector(openPreen), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Ayarlar…"), action: #selector(openSettings), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Preen'den Çık"), action: #selector(quit), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        // Attached only while it is open; otherwise every click would show it.
        item?.menu = menu
        item?.button?.performClick(nil)
        item?.menu = nil
    }

    @objc private func openPreen() { MainWindow.open() }
    @objc private func openSettings() { SettingsWindow.open() }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Opens Settings from code that has no SwiftUI environment.
@MainActor
enum SettingsWindow {
    /// SwiftUI hands this out only inside its scenes. The menu bar commands
    /// exist whether or not a window does, so they pass it on.
    static var action: OpenSettingsAction?

    static func open() {
        NSApp.activate(ignoringOtherApps: true)
        action?()
    }
}
