// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@Suite("System versions and offered updates")
struct SystemVersionTests {

    @Test("A system runs apps for its own and older versions", arguments: [
        ("17.0", "17"), ("17", "17.0"), ("16.4", "16.10"), ("15.0", "26.1"), ("18.0", "18.0 beta"),
    ])
    func supported(_ minimum: String, _ system: String) {
        #expect(SystemVersion.isSupported(minimum: minimum, on: system))
    }

    @Test("A system does not run apps for later versions", arguments: [
        ("17.0.1", "17.0"), ("16.10", "16.4"), ("26.0", "18.5"),
    ])
    func unsupported(_ minimum: String, _ system: String) {
        #expect(!SystemVersion.isSupported(minimum: minimum, on: system))
    }

    @Test("An unknown version is left to the device")
    func unknown() {
        #expect(SystemVersion.isSupported(minimum: nil, on: "15.0"))
        #expect(SystemVersion.isSupported(minimum: "17.0", on: nil))
        #expect(SystemVersion.isSupported(minimum: "17.0", on: ""))
        #expect(SystemVersion.isSupported(minimum: "any", on: "15.0"))
    }

    // MARK: Offered updates

    private let versions = [("3.0", "18.0"), ("2.0", "16.0"), ("1.0", "14.0")].map { version, minimum in
        AppVersion(version: version, date: .distantPast, downloadURL: URL(string: "https://files.example/a.ipa")!,
                   sizeBytes: 1, minOSVersion: minimum)
    }

    private func offered(_ change: (inout LibraryApp) -> Void = { _ in }, systems: [String?] = []) -> String? {
        var app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        change(&app)
        let installs = systems.map { system in
            var record = Fixtures.installRecord(app, udid: UUID().uuidString)
            record.deviceOSVersion = system
            return record
        }
        return AppModel.offeredVersion(for: app, among: versions, installs: installs)?.version
    }

    @Test("An update that missed a device stays on offer")
    func offersToLeftBehindDevice() {
        var app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        app.version = "3.0"
        var updated = Fixtures.installRecord(app, udid: "A"), behind = Fixtures.installRecord(app, udid: "B")
        updated.installedVersion = "3.0"
        behind.installedVersion = "1.0"
        #expect(AppModel.offeredVersion(for: app, among: versions, installs: [updated]) == nil)
        #expect(AppModel.offeredVersion(for: app, among: versions, installs: [updated, behind])?.version == "3.0")
    }

    @Test("Offers the newest version a device with the app can run")
    func offersRunnable() {
        #expect(offered() == "3.0")
        #expect(offered(systems: ["17.0"]) == "2.0")
        #expect(offered(systems: ["17.0", "18.1"]) == "3.0")
        #expect(offered(systems: ["15.0"]) == nil)
        #expect(offered(systems: [nil]) == "3.0")
    }

    @Test("A skipped version and older ones are not offered")
    func skipped() {
        #expect(offered({ $0.skippedVersion = "3.0" }) == nil)
        #expect(offered({ $0.skippedVersion = "2.0" }) == "3.0")
        #expect(offered({ $0.ignoresUpdates = true }) == nil)
    }

    // MARK: Sources

    @Test("Source apps are sorted, and categories merged by the name shown")
    func sorting() {
        var b = Fixtures.storeApp("Beta", bundleID: "b")
        var a = Fixtures.storeApp("alpha", bundleID: "a")
        b.category = "games"
        a.category = "Game"
        a.versions[0].sizeBytes = 5
        a.versions[0].date = .distantPast
        #expect(SourceSort.source.sorted([b, a]).map(\.name) == ["Beta", "alpha"])
        #expect(SourceSort.name.sorted([b, a]).map(\.name) == ["alpha", "Beta"])
        #expect(SourceSort.size.sorted([b, a]).map(\.name) == ["alpha", "Beta"])
        #expect(SourceSort.updated.sorted([a, b]).map(\.name) == ["Beta", "alpha"])
        #expect(SourceCategory.titles(in: [a, b]).count == 1)
    }
}
