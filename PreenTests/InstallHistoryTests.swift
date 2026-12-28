// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Install records staying with their app, and what the next install reuses.
@Suite("Install history")
@MainActor
struct InstallHistoryTests {

    private let oldFile = URL(fileURLWithPath: "/tmp/preen-tests/app-1.0.ipa")
    private let newFile = URL(fileURLWithPath: "/tmp/preen-tests/app-2.0.ipa")

    private func app(_ version: String, file: URL?, minimum: String? = nil,
                     state: LibraryApp.State = .downloaded) -> LibraryApp {
        var app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha", version: version, state: state)
        app.localIPAURL = file
        app.minOSVersion = minimum
        return app
    }

    // MARK: Replacing a Library entry

    @Test("An update keeps the entry's id, records and update choices")
    func updateKeepsRecords() {
        var old = app("1.0", file: oldFile, state: .installed)
        old.ignoresUpdates = true
        old.skippedVersion = "1.5"
        let record = Fixtures.installRecord(old, udid: "A")
        let result = InstallHistory.replacing(with: app("2.0", file: newFile), in: [old], records: [record])

        #expect(result.library.count == 1)
        #expect(result.entry.id == old.id)
        #expect(result.entry.version == "2.0")
        #expect(result.entry.ignoresUpdates == true)
        #expect(result.entry.skippedVersion == "1.5")
        #expect(result.records.first?.libraryAppID == old.id)
        #expect(result.filesToDelete == [oldFile])
    }

    @Test("Importing the same version again keeps the installed state and the file")
    func reimport() {
        let old = app("1.0", file: oldFile, state: .installed)
        let result = InstallHistory.replacing(with: app("1.0", file: oldFile), in: [old],
                                              records: [Fixtures.installRecord(old, udid: "A")])
        #expect(result.entry.state == .installed)
        #expect(result.filesToDelete.isEmpty)
    }

    @Test("A device that cannot run the new version keeps the old file until it can")
    func keepsOldFile() throws {
        let old = app("1.0", file: oldFile, state: .installed)
        var stuck = Fixtures.installRecord(old, udid: "OLD")
        stuck.deviceOSVersion = "15.8"
        var current = Fixtures.installRecord(old, udid: "NEW")
        current.deviceOSVersion = "18.0"
        let result = InstallHistory.replacing(with: app("2.0", file: newFile, minimum: "17.0"),
                                              in: [old], records: [stuck, current])
        #expect(result.records[0].keptIPAURL == oldFile)
        #expect(result.records[1].keptIPAURL == nil)
        #expect(result.filesToDelete.isEmpty)

        let device = Device(name: "iPhone", kind: .iphone, osVersion: "17.1", udid: "OLD", connection: .usb)
        let updated = InstallHistory.updatingSystems(of: [device], in: result.records, library: result.library)
        #expect(updated[0].deviceOSVersion == "17.1")
        #expect(updated[0].keptIPAURL == nil)
        #expect(InstallHistory.unused([oldFile], library: result.library, records: updated) == [oldFile])
    }

    @Test("While a device's system is unknown, the file it needs is kept")
    func keepsFileForUnknownSystem() {
        let old = app("1.0", file: oldFile, minimum: "15.0", state: .installed)
        let record = Fixtures.installRecord(old, udid: "A")
        let stricter = InstallHistory.replacing(with: app("2.0", file: newFile, minimum: "18.0"),
                                                in: [old], records: [record])
        #expect(stricter.records[0].keptIPAURL == oldFile)
        #expect(stricter.filesToDelete.isEmpty)
        let same = InstallHistory.replacing(with: app("2.0", file: newFile, minimum: "15.0"),
                                            in: [old], records: [record])
        #expect(same.records[0].keptIPAURL == nil)
        #expect(same.filesToDelete == [oldFile])
    }

    @Test("A record without a version is not renewed with an older one")
    func keepsNewerFile() {
        let old = app("2.0", file: newFile, state: .installed)
        let result = InstallHistory.replacing(with: app("1.0", file: oldFile), in: [old],
                                              records: [Fixtures.installRecord(old, udid: "A")])
        #expect(result.records[0].installedVersion == "2.0")
        #expect(result.records[0].keptIPAURL == newFile)
        #expect(result.filesToDelete.isEmpty)
    }

    // MARK: Jobs

    @Test("Devices with the same name do not share a queued job")
    func jobsTellDevicesApart() {
        let entry = app("1.0", file: nil)
        let model = AppModel(library: [entry])
        let first = Fixtures.installRecord(entry, udid: "A"), second = Fixtures.installRecord(entry, udid: "B")
        let job = InstallJob(appName: entry.name, deviceName: first.deviceName)
        job.recordID = first.id
        model.jobs = [job]
        #expect(model.isRefreshQueued(first))
        #expect(!model.isRefreshQueued(second))
        job.recordID = nil
        job.targetUDID = "B"
        job.targetBundleID = entry.bundleIdentifier
        #expect(!model.isRefreshQueued(first))
        #expect(model.isRefreshQueued(second))
    }

    // MARK: Relinking

    @Test("Records that lost their entry find the app again, also with a team suffix")
    func relinks() {
        let entry = app("2.0", file: newFile)
        var plain = Fixtures.installRecord(entry, udid: "A")
        plain.libraryAppID = UUID()
        var suffixed = plain
        suffixed.bundleIdentifier = "com.example.alpha.\(Fixtures.teamID)"
        var other = plain
        other.bundleIdentifier = "com.example.alpha.widget"
        let result = InstallHistory.relinking([plain, suffixed, other], to: [entry])
        #expect(result[0].libraryAppID == entry.id)
        #expect(result[1].libraryAppID == entry.id)
        #expect(result[2].libraryAppID == plain.libraryAppID)
    }

    @Test("An iPhone record is not linked to an Apple TV app")
    func relinkPlatform() {
        let tv = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha", platform: .tvos)
        var record = Fixtures.installRecord(tv, udid: "A")
        record.libraryAppID = UUID()
        #expect(InstallHistory.relinking([record], to: [tv]) == [record])
    }

    // MARK: Options

    @Test("The next install starts with the last one's options, without an old version number")
    func reusesOptions() {
        var record = Fixtures.installRecord(app("1.0", file: nil), udid: "A")
        record.installedVersion = "1.0"
        record.options.displayName = "Mine"
        record.options.bundleVersion = "9.9"
        #expect(InstallHistory.options(from: record, installing: "1.0") == record.options)
        let next = InstallHistory.options(from: record, installing: "2.0")
        #expect(next.displayName == "Mine")
        #expect(next.bundleVersion.isEmpty)
        #expect(InstallHistory.options(from: nil, installing: "2.0") == .none)
        record.mode = .keepSignature
        #expect(InstallHistory.options(from: record, installing: "1.0") == .none)
    }

    @Test("The last install is found under a custom bundle id")
    func lastInstallCustomID() {
        let entry = app("1.0", file: nil)
        let model = AppModel(library: [entry])
        var record = Fixtures.installRecord(entry, udid: "A")
        record.bundleIdentifier = "org.example.renamed"
        model.installRecords = [record]
        #expect(model.lastInstall(of: "com.example.alpha", on: "A") == record)
        #expect(model.lastInstall(of: "com.example.alpha", on: "B") == nil)
        #expect(model.lastInstall(of: "com.example.other", on: nil) == nil)
    }

    @Test("Records saved by earlier versions still load")
    func decodesOldRecord() throws {
        let record = Fixtures.installRecord(app("1.0", file: nil), udid: "A")
        let json = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        #expect(!json.contains("installedVersion"))
        #expect(try JSONDecoder().decode(InstallRecord.self, from: Data(json.utf8)) == record)
    }

    // MARK: Updating everything

    private func connected(_ version: String) -> Device {
        Device(name: "iPhone", kind: .iphone, osVersion: version, udid: "A", connection: .usb,
               isPaired: true, isConnected: true)
    }

    private func version(_ version: String, minimum: String? = nil) -> AppVersion {
        AppVersion(version: version, date: .distantPast, downloadURL: URL(string: "https://files.example/a.ipa")!,
                   sizeBytes: 1, minOSVersion: minimum)
    }

    @Test("An update repeats the choices of the last install")
    func updateRequest() throws {
        let model = AppModel()
        var record = Fixtures.installRecord(app("1.0", file: nil), udid: "A", mode: .adhoc)
        record.options.displayName = "Mine"
        model.devices = [connected("18.0")]
        let request = try model.updateRequest(for: record, to: version("2.0")).get()
        #expect(request.mode == .adhoc)
        #expect(request.device?.udid == "A")
        #expect(request.options.displayName == "Mine")
        #expect(!request.removeExisting)
    }

    @Test("An update is left out when it cannot work")
    func updateRequestProblems() {
        let model = AppModel()
        let record = Fixtures.installRecord(app("1.0", file: nil), udid: "A", mode: .adhoc)
        func fails(_ record: InstallRecord, _ version: AppVersion) -> Bool {
            if case .failure = model.updateRequest(for: record, to: version) { return true }
            return false
        }
        #expect(fails(record, version("2.0")))
        model.devices = [connected("16.0")]
        #expect(fails(record, version("2.0", minimum: "17.0")))
        #expect(!fails(record, version("2.0", minimum: "16.0")))
        var own = record
        own.mode = .keepSignature
        #expect(fails(own, version("2.0")))
        var signed = record
        signed.mode = .certificate
        #expect(fails(signed, version("2.0")))
    }
}

@Suite("Installs deleted on the device")
struct MissingInstallTests {
    private let record = Fixtures.installRecord(
        Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha"), udid: "A")

    private func missing(_ installed: [String], on udid: String = "A", after seconds: TimeInterval = 60) -> [InstallRecord] {
        let apps = installed.map {
            DeviceApp(bundleIdentifier: $0, name: $0, version: "1.0", build: "1", isSideloaded: true)
        }
        return InstallHistory.missing(from: apps, on: udid, listedAt: record.installedAt.addingTimeInterval(seconds),
                                      in: [record])
    }

    @Test("Only a record whose app is gone from its own device is missing")
    func missingRecords() {
        #expect(missing(["com.example.beta"]) == [record])
        #expect(missing(["com.example.alpha", "com.example.beta"]).isEmpty)
        // Another copy of the app does not stand in for this one.
        #expect(missing(["com.example.alpha.A1B2C3D4E5"]) == [record])
        #expect(missing(["com.example.beta"], on: "B").isEmpty)
    }

    @Test("An empty list, or one older than the install, proves nothing")
    func noProof() {
        #expect(missing([]).isEmpty)
        #expect(missing(["com.example.beta"], after: -1).isEmpty)
    }
}

@Suite("Saved passwords")
struct SavedPasswordTests {
    @Test("A refused password is not a missing one")
    func refusedIsNotMissing() throws {
        #expect(try KeychainAccessError.found(errSecSuccess))
        #expect(try !KeychainAccessError.found(errSecItemNotFound))
        for status in [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed] {
            #expect(throws: KeychainAccessError(status: status)) { try KeychainAccessError.found(status) }
        }
    }

    @Test("Looking up a password that was never saved finds nothing")
    func neverSaved() throws {
        #expect(try Keychain.password(for: UUID()) == nil)
    }
}
