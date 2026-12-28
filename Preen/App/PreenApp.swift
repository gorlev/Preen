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
    @State private var model = AppModel.shared
    @State private var router = AppRouter.shared
    @State private var updater = AppUpdater.shared

    var body: some Scene {
        // One main window: Preen manages a single library, so a second copy
        // of the same window would only show the same data twice.
        Window("Preen", id: MainWindow.id) {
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
    }
}
