// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// Detects a unit test run. The test bundle is loaded into Preen.app as its
/// host, which shares the user's bundle id, preferences and Keychain, so a
/// test run starts a bare app instead (`TestHostApp`): no windows, no model
/// loaded from disk, no device polling, no source refreshes, no Sparkle, no
/// notifications and no widget snapshot. Tests build their own models with
/// sample data.
enum TestEnvironment {
    /// Set by xcodebuild and Xcode for the host process of a test bundle,
    /// before `main` runs.
    static let isActive: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || env["XCTestSessionIdentifier"] != nil
    }()
}

/// The app that hosts unit tests: nothing but an empty, hidden process.
struct TestHostApp: App {
    @NSApplicationDelegateAdaptor(TestHostDelegate.self) private var delegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

final class TestHostDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // No Dock icon or menu bar while tests run.
        NSApp.setActivationPolicy(.prohibited)
    }
}
