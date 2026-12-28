// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

struct HomePlanTests {
    private let film = IncomingApp(origin: .file(URL(fileURLWithPath: "/film.ipa")), name: "Film", bundleIdentifier: "film", version: "1")

    private func plan(_ apps: [ManagedApp], installing: IncomingApp? = nil) -> HomePlan {
        HomePlan(apps: apps, installing: installing, now: Sample.now)
    }

    @Test func theFirstToRunOutIsOnTop() {
        let (late, soon, gone) = (Sample.app("late", days: 200), Sample.app("soon", days: 2), Sample.app("gone", days: -2))
        #expect(plan([late, soon, gone]).entries.map(\.id) == [gone.id, soon.id, late.id])
        #expect(plan([late, soon, gone]).headline == .expired([gone]))
        #expect(plan([late]).headline == .allOpen)
        #expect(plan([]).headline == .noApps)
    }

    @Test func aNewAppComesLastAndAnUpdateInPlace() {
        let app = Sample.app("a", days: 5)
        #expect(plan([app], installing: film).entries == [.app(app), .new(film)])
        var update = film
        update.replaces = app.id
        #expect(plan([app], installing: update).entries == [.app(app)])
    }
}
