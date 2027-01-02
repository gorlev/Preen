// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// The same app a second time next to the first. What the bundle ids look like
/// is tested with the iPhone app, which shares that code.
@Suite("Second copies")
@MainActor
struct AppCopyTests {
    private let team = Fixtures.teamID
    private let alpha = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha", version: "2.0")

    private func record(_ bundleID: String, installedAt: Double = 0, mode: SigningMode = .appleID) -> InstallRecord {
        var record = Fixtures.installRecord(alpha, udid: Fixtures.udid, mode: mode)
        record.bundleIdentifier = bundleID
        record.installedAt = Date(timeIntervalSinceReferenceDate: 800_000_000 + installedAt)
        if AppCopies.isCopy(bundleID) {
            record.options.bundleIdentifier = "com.example.alpha.copy2"
            record.options.displayName = "Alpha 2"
        }
        return record
    }

    private func deviceApp(_ bundleID: String, team: String? = Fixtures.teamID) -> DeviceApp {
        DeviceApp(bundleIdentifier: bundleID, name: "Alpha", version: "1", build: "1", isSideloaded: true, teamID: team,
                  applicationIdentifier: team.map { "\($0).\(bundleID)" })
    }

    @Test("Installing the app again starts from its own last install, not the copy's")
    func lastInstall() {
        let model = AppModel(library: [alpha])
        let (first, copy) = (record("com.example.alpha.\(team)"), record("com.example.alpha.copy2.\(team)", installedAt: 60))
        model.installRecords = [first, copy]
        #expect(model.lastInstall(of: "com.example.alpha", on: Fixtures.udid) == first)
        model.installRecords = [copy]
        #expect(model.lastInstall(of: "com.example.alpha", on: nil) == nil)
    }

    @Test("A copy belongs to the Library entry of its app")
    func belongsToTheApp() {
        var lost = record("com.example.alpha.copy2.\(team)")
        lost.libraryAppID = UUID()
        #expect(InstallHistory.relinking([lost], to: [alpha])[0].libraryAppID == alpha.id)
        #expect(!InstallHistory.matches(lost, Fixtures.libraryApp("Beta", bundleID: "com.example.beta")))

        let model = AppModel(library: [alpha])
        #expect(model.libraryApp(for: deviceApp("com.example.alpha.copy2.\(team)"))?.id == alpha.id)
        #expect(model.libraryApp(for: deviceApp("com.example.alpha.widget")) == nil)
    }

    @Test("The phone learns where a copy is from")
    func origin() {
        let copy = record("com.example.alpha.copy2.\(team)")
        let source = Fixtures.source("One", apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")])
        let origins = PhoneClient.origins(of: [copy], on: Fixtures.udid, library: [alpha], sources: [source])
        #expect(origins.map(\.installedBundleIdentifier) == [copy.bundleIdentifier] && origins.map(\.bundleIdentifier) == ["com.example.alpha"])
    }

    @Test("An install of the app is not one of the copy, and the other way round")
    func jobs() {
        let (first, copy) = (record("com.example.alpha.\(team)"), record("com.example.alpha.copy2.\(team)"))
        func job(_ options: SigningOptions) -> InstallJob {
            let job = InstallJob(appName: "Alpha", deviceName: "iPhone")
            job.setTarget(InstallRequest(mode: .appleID, destination: .device, device: Fixtures.device(), options: options),
                          bundleIdentifier: "com.example.alpha")
            return job
        }
        #expect(job(.none).installs(first) && !job(.none).installs(copy))
        #expect(job(copy.options).installs(copy) && !job(copy.options).installs(first))
    }

    @Test("Signing with the Apple ID updates neither in place of the other")
    func inPlace() {
        // The first one is under a wildcard App ID, with its plain bundle id.
        var first = deviceApp("com.example.alpha")
        first.applicationIdentifier = "\(team).*"
        let apps = [first, deviceApp("com.example.alpha.copy2.\(team)")]
        #expect(InPlaceUpdate.find("com.example.alpha.copy2", isCustom: true, record: nil, in: apps, team: team) == nil)
        #expect(InPlaceUpdate.find("com.example.alpha", record: nil, in: apps, team: team)?.bundleIdentifier == "com.example.alpha")
    }

    @Test("Only a copy is signed with a keychain group of its own")
    func separatesData() {
        func separates(_ bundleID: String) -> Bool {
            var options = SigningOptions()
            options.bundleIdentifier = bundleID
            let target = ZsignSignOptions()
            Signer.apply(options, to: target)
            return target.separatesData
        }
        #expect(separates("com.example.alpha.copy2") && separates("com.example.alpha.copy2.\(team)"))
        #expect(!separates("") && !separates("com.example.alpha.\(team)") && !separates("com.example.renamed"))
    }

    @Test("A profile covers a copy only as a wildcard or by name")
    func profiles() {
        let copy = "com.example.alpha.copy2"
        #expect(AppCopies.covers("\(team).*", copy) && AppCopies.covers("\(team).com.example.*", copy) && AppCopies.covers("\(team).\(copy)", copy))
        #expect(!AppCopies.covers("\(team).com.example.alpha", copy) && !AppCopies.covers("\(team).org.*", copy))
    }
}
