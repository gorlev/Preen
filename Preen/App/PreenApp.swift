// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
struct PreenApp: App {
    @State private var model = SnapshotMode.isActive ? AppModel.preview : AppModel.live()
    @State private var router = AppRouter()

    var body: some Scene {
        // One main window: Preen manages a single library, so a second copy
        // of the same window would only show the same data twice.
        Window("Preen", id: "main") {
            RootView()
                .environment(model)
                .environment(router)
                .frame(minWidth: 960, minHeight: 540)
        }
        .defaultSize(width: 1200, height: 720)
        .commands {
            SidebarCommands()
            ToolbarCommands()
            PreenCommands(router: router, model: model)
        }

        Window("İmzalama Rehberi", id: GuideWindow.id) {
            SigningGuideView()
                .frame(minWidth: 520, minHeight: 420)
        }
        .defaultSize(width: 640, height: 760)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
