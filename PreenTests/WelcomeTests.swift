// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@MainActor
struct WelcomeTests {
    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "WelcomeTests-\(UUID().uuidString)"))
    }

    @Test func welcomesOnTheFirstStartUntilItWasSeen() throws {
        let defaults = try defaults()
        #expect(Welcome.isNeeded(defaults: defaults))
        // The sources are added behind the sheet; it was not closed yet.
        defaults.set(true, forKey: AppModel.didSeedKey)
        #expect(Welcome.isNeeded(defaults: defaults))
        defaults.set(true, forKey: Welcome.key)
        #expect(!Welcome.isNeeded(defaults: defaults))
    }

    @Test func leavesPeopleAloneWhoUsedPreenBefore() throws {
        let defaults = try defaults()
        defaults.set(true, forKey: AppModel.didSeedKey)
        #expect(!Welcome.isNeeded(defaults: defaults))
        #expect(!Welcome.isNeeded(defaults: defaults))
    }
}
