// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
struct PreenMobileApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = PreenMobileApp.makeModel()

    var body: some Scene {
        WindowGroup {
            if Self.isTesting {
                Color.clear
            } else {
                RootView().environment(model)
            }
        }
    }

    /// Tests run inside the app and make their own models.
    private static let isTesting = NSClassFromString("XCTestCase") != nil

    private static func makeModel() -> PhoneModel {
        #if DEBUG
        if let sample = SampleScreen.requested {
            let model = SampleData.model(for: sample)
            QuickActions.model = model
            return model
        }
        #endif
        let model = PhoneModel(backend: LivePhoneBackend(), reminders: ReminderScheduler(),
                               isLocalNetworkDenied: { await LocalNetworkPermission.isDenied() },
                               newestPreen: ReleaseFeed.newestVersion)
        QuickActions.model = model
        AppEvents.start(with: model)
        return model
    }
}
