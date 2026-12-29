// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@MainActor
struct WelcomeTests {
    @Test func welcomesOnceAndNobodyWhoUsedPreenBefore() throws {
        let defaults = try #require(UserDefaults(suiteName: "WelcomeTests-\(UUID().uuidString)"))
        let store = Sample.store()
        #expect(Welcome.isNeeded(defaults: defaults, store: store))
        defaults.set(true, forKey: Welcome.key)
        #expect(!Welcome.isNeeded(defaults: defaults, store: store))

        defaults.removeObject(forKey: Welcome.key)
        try store.prepare()
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", records: []))
        #expect(!Welcome.isNeeded(defaults: defaults, store: store))
    }

    @Test func remindersChosenInTheWelcomeStartWithTheSetup() async throws {
        let store = Sample.store()
        let model = PhoneModel(store: store, backend: FakePhoneBackend(), reminders: RecordingReminders(),
                               ownBundleIdentifier: Sample.ownID, now: { Sample.now })
        model.defaults = try #require(UserDefaults(suiteName: "WelcomeTests-\(UUID().uuidString)"))
        await model.turnOnRemindersFromWelcome()
        #expect(model.remindersOn)

        model.state = LocalState(deviceUDID: "PHONE", deviceName: "iPhone", records: [])
        await model.updateReminders()
        #expect(model.state?.remindersEnabled == true)
        #expect(store.load()?.remindersEnabled == true)

        // Turned off later, it stays off.
        await model.setReminders(false)
        await model.updateReminders()
        #expect(model.state?.remindersEnabled == false)
    }
}
