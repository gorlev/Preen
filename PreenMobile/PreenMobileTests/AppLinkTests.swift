// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Which link opens an installed app.
struct AppLinkTests {
    private func app(_ id: String, _ name: String, _ schemes: [String]) -> DeviceApp {
        var app = Sample.deviceApp(id)
        (app.name, app.urlSchemes) = (name, schemes)
        return app
    }

    private func link(_ app: DeviceApp, others: [DeviceApp] = []) -> String? {
        AppLink.url(for: app, among: others + [app])?.absoluteString
    }

    @Test func theSchemeFromSigningComesFirst() {
        #expect(link(app("com.Example.App", "App", ["app", "preen-app-com.example.app"])) == "preen-app-com.example.app://")
        // Left over from a signature with another bundle id.
        #expect(link(app("com.example.app", "App", ["preen-app-org.other"])) == nil)
    }

    @Test func theAppsOwnSchemeIsTheNextBest() {
        #expect(link(app("com.stremio.one.TEAM", "Stremio", ["fb123456", "magnet", "stremio"])) == "stremio://")
        #expect(link(app("com.example.app", "App", ["other"])) == "other://")
        #expect(link(app("com.example.app", "App", ["fb123", "com.googleusercontent.apps.1", "https"])) == nil)
        #expect(link(app("com.example.app", "App", [])) == nil)
    }

    @Test func aSharedSchemeCouldOpenTheWrongApp() {
        let original = app("com.example.tube", "Tube", ["tube"])
        #expect(link(app("com.example.tube.TEAM", "Tube", ["Tube"]), others: [original]) == nil)
    }
}
