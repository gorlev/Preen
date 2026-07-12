// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
struct PreenApp: App {
    @State private var model = AppModel.preview

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
        }

        Settings {
            SettingsView()
                .environment(model)
                .frame(width: 480, height: 360)
        }
    }
}
