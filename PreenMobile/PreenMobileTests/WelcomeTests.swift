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
}
