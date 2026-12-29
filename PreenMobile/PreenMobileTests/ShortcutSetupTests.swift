// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

struct ShortcutSetupTests {
    @Test func comingBackOpensTheNextStepButDoesNotFinish() {
        #expect(ShortcutSetup.add.afterReturning == .turnOn)
        #expect(ShortcutSetup.turnOn.afterReturning == .run)
        #expect(ShortcutSetup.run.afterReturning == .run)
        #expect(ShortcutSetup.finished.afterReturning == .finished)
    }

    @Test func theLinkFinishesOnlyTheLastStep() throws {
        let defaults = try #require(UserDefaults(suiteName: "ShortcutSetupTests-\(UUID().uuidString)"))
        ShortcutSetup.renewLinkArrived(defaults: defaults)
        #expect(defaults.integer(forKey: ShortcutSetup.key) == ShortcutSetup.add.rawValue)
        defaults.set(ShortcutSetup.run.rawValue, forKey: ShortcutSetup.key)
        ShortcutSetup.renewLinkArrived(defaults: defaults)
        #expect(defaults.integer(forKey: ShortcutSetup.key) == ShortcutSetup.finished.rawValue)
    }
}
