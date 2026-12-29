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

    /// Goes to the Home Screen first: an app that just ends looks like a crash.
    private static func quit() async {
        UIApplication.shared.perform(Selector(("suspend")))
        try? await Task.sleep(for: .seconds(1))
        exit(0)
    }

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
                               newestPreen: PublishedPreen.fetch, quit: quit)
        QuickActions.model = model
        AppEvents.start(with: model)
        return model
    }
}
