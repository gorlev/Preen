// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@MainActor
@Suite("Version comparison and update matching")
struct UpdateMatchingTests {

    @Test("A later version is newer", arguments: [
        ("2.10", "2.9"),
        ("1.0.1", "1.0"),
        ("10.0", "9.9.9"),
        ("1.2", " 1.1 "),
        ("2025.11.3", "2025.2.30"),
    ])
    func newer(_ candidate: String, _ current: String) {
        #expect(AppModel.isNewer(candidate, than: current))
    }

    @Test("The same or an older version is not newer", arguments: [
        ("2.9", "2.10"),
        ("1.0", "1.0"),
        (" 1.0", "1.0 "),
        ("1.0", "1.0.1"),
        ("0.9", "1.0"),
    ])
    func notNewer(_ candidate: String, _ current: String) {
        #expect(!AppModel.isNewer(candidate, than: current))
    }

    @Test("Matches by bundle ID across sources")
    func matchesByBundleID() {
        let app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        let sources = [
            Fixtures.source("One", apps: [Fixtures.storeApp("Other", bundleID: "com.example.other")]),
            Fixtures.source("Two", apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha", version: "2.0")]),
        ]
        let candidates = AppModel.sourceCandidates(for: app, in: sources)
        #expect(candidates.map(\.source.name) == ["Two"])
        #expect(candidates.first?.app.latest?.version == "2.0")
    }

    @Test("Prefers the source the app was downloaded from")
    func prefersOwnSource() {
        let app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha", sourceName: "Two")
        let sources = [
            Fixtures.source("One", apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")]),
            Fixtures.source("Two", apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")]),
        ]
        #expect(AppModel.sourceCandidates(for: app, in: sources).map(\.source.name) == ["Two"])
    }

    @Test("Falls back to every source when its own no longer lists the app")
    func fallsBackWhenOwnSourceIsGone() {
        let app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha", sourceName: "Removed")
        let sources = [
            Fixtures.source("One", apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")]),
            Fixtures.source("Two", apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")]),
        ]
        #expect(AppModel.sourceCandidates(for: app, in: sources).map(\.source.name) == ["One", "Two"])
    }

    @Test("No candidates for an app no source lists")
    func noCandidates() {
        let app = Fixtures.libraryApp("Local", bundleID: "com.example.local")
        let sources = [Fixtures.source("One", apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")])]
        #expect(AppModel.sourceCandidates(for: app, in: sources).isEmpty)
    }

    @Test("Builds that share a bundle ID are told apart by name")
    func buildsWithOneBundleID() {
        let full = Fixtures.storeApp("Alpha", bundleID: "com.example.alpha"), light = Fixtures.storeApp("Alpha Light", bundleID: "com.example.alpha")
        let source = Fixtures.source("One", apps: [full, light])
        var app = Fixtures.libraryApp("Alpha Light", bundleID: "com.example.alpha", sourceName: "One")
        #expect(AppModel.sourceCandidates(for: app, in: [source]).map(\.app.name) == ["Alpha Light"])
        app.downloadURL = light.latest?.downloadURL
        #expect(AppModel.isOtherBuild(app, than: full))
        #expect(!AppModel.isOtherBuild(app, than: light))
        app.name = "Renamed"
        #expect(AppModel.sourceCandidates(for: app, in: [source]).map(\.app.name) == ["Alpha"])

        let again = Fixtures.source("One", apps: [Fixtures.storeApp("Alpha Light", bundleID: "com.example.alpha"),
                                                  Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")]).preservingIdentity(of: source)
        #expect(again.apps.map(\.id) == [light.id, full.id])
        let renamed = Fixtures.source("One", apps: [Fixtures.storeApp("Beta", bundleID: "com.example.alpha"),
                                                    Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")]).preservingIdentity(of: source)
        #expect(renamed.apps.map(\.id) == [light.id, full.id])
    }
}
