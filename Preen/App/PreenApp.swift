// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Starts the app, or a bare host while unit tests run (TestEnvironment.swift).
@main
enum PreenMain {
    static func main() {
        if TestEnvironment.isActive {
            TestHostApp.main()
        } else {
            PreenApp.main()
        }
    }
}

struct PreenApp: App {
    @NSApplicationDelegateAdaptor(PreenAppDelegate.self) private var appDelegate
    @AppStorage(AutoRefreshSettings.menuBarKey) private var showsMenuBarExtra = true
    @State private var model = AppModel.shared
    @State private var router = AppRouter()
    @State private var updater = AppUpdater()

    var body: some Scene {
        // One main window: Preen manages a single library, so a second copy
        // of the same window would only show the same data twice.
        Window("Preen", id: "main") {
            RootView()
                .environment(model)
                .environment(router)
                .frame(minWidth: 960, minHeight: 540)
                .task { await Diagnostics.runHeadlessIfRequested(model) }
        }
        .defaultSize(width: 1200, height: 720)
        .commands {
            SidebarCommands()
            ToolbarCommands()
            PreenCommands(router: router, model: model, updater: updater)
        }

        Window("İmzalama Rehberi", id: GuideWindow.id) {
            SigningGuideView()
                .frame(minWidth: 520, minHeight: 420)
        }
        .defaultSize(width: 640, height: 760)
        .windowResizability(.contentMinSize)

        Window("Cihaz Günlüğü", id: DeviceLogWindow.id) {
            DeviceLogView()
                .environment(model)
                .frame(minWidth: 620, minHeight: 360)
        }
        .defaultSize(width: 860, height: 560)

        Window("Üçüncü Taraf Lisansları", id: LicensesWindow.id) {
            LicensesView()
                .frame(minWidth: 480, minHeight: 320)
        }
        .defaultSize(width: 680, height: 720)

        Settings {
            SettingsView()
                .environment(model)
                .environment(updater)
        }

        // MenuBarExtra writes its binding back on every scene update; writing
        // the same value to UserDefaults again would re-render the app and
        // loop, so only real changes are stored.
        MenuBarExtra(isInserted: Binding(
            get: { showsMenuBarExtra && !SnapshotMode.isActive },
            set: { if $0 != showsMenuBarExtra && !SnapshotMode.isActive { showsMenuBarExtra = $0 } })) {
            MenuBarContent()
                .environment(model)
                .environment(router)
        } label: {
            Label("Preen", systemImage: "arrow.triangle.2.circlepath")
        }
    }
}
