// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
struct ProbeApp: App {
    @State private var runner = ProbeRunner()

    init() {
        ProbeLog.shared.startBackendLog()
    }

    var body: some Scene {
        WindowGroup {
            ProbeView(runner: runner)
                .task { runner.start(arguments: ProcessInfo.processInfo.arguments) }
        }
    }
}
