// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Setting up from a pairing file, and a Mac that comes later.
@MainActor
struct SetupTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()

    private func makeModel() async -> PhoneModel {
        backend.installed = [Sample.deviceApp(Sample.ownID)]
        backend.profileList = [InstalledProfile(applicationIdentifier: "TEAM.\(Sample.ownID)", expiresAt: Sample.days(6),
                                                certificateSerials: ["AB12"])]
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: { Sample.now }, passwords: PasswordStore(service: "tests.setup"))
        await model.activate()
        return model
    }

    private func file(udid: String? = nil, without key: String? = nil) throws -> URL {
        var record: [String: Any] = ["HostID": "HOST", "SystemBUID": "BUID", "WiFiMACAddress": "00:00:00:00:00:00"]
        for name in ["DeviceCertificate", "HostCertificate", "HostPrivateKey", "RootCertificate", "RootPrivateKey"] {
            record[name] = Data(name.utf8)
        }
        record["UDID"] = udid
        if let key { record[key] = nil }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mobiledevicepairing")
        try PropertyListSerialization.data(fromPropertyList: record, format: .xml, options: 0).write(to: url)
        return url
    }

    @Test func setsUpFromAPairingFile() async throws {
        let model = await makeModel()
        #expect(model.phase == .notSetUp)
        await model.setUp(withPairingFile: try file(udid: "phone"))
        #expect(model.phase == .ready && model.problem == nil && !model.isBusy)
        #expect(store.load()?.deviceUDID == "PHONE" && model.account == nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.pairing.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(!store.exists(store.root.appending(path: "pairing-new.plist")))
        // Preen renews itself too.
        let preen = try #require(model.apps.first)
        #expect(preen.isPreen && preen.isRenewable && preen.expiresAt == Sample.days(6))
        #expect(preen.record.certificateSerial == "AB12" && preen.record.inPlaceAppID == nil)
    }

    @Test func refusesOtherFilesAndPhones() async throws {
        let model = await makeModel()
        await model.setUp(withPairingFile: try file(without: "HostPrivateKey"))
        #expect(model.problem?.kind == .pairing(.unreadable))
        await model.setUp(withPairingFile: try file(udid: "OTHER"))
        #expect(model.problem?.kind == .pairing(.otherPhone))
        backend.identityError = PhoneProblem(.pairing(.otherPhone))
        await model.setUp(withPairingFile: try file())
        #expect(model.problem?.kind == .pairing(.otherPhone) && model.phase == .notSetUp && !model.isBusy)
        #expect(!store.exists(store.pairing) && store.load() == nil)
    }

    @Test func asksForWiFi() async throws {
        let model = await makeModel()
        backend.interfaceList = []
        let work = Task { await model.setUp(withPairingFile: try file()) }
        for _ in 0..<500 where model.sheet != .wifi { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.sheet == .wifi)
        model.closeSheet(false)
        try await work.value
        #expect(model.problem?.kind == .noWiFi && model.phase == .notSetUp)
    }

    @Test func aMacThatComesLaterAddsToWhatIsHere() async throws {
        let model = await makeModel()
        await model.setUp(withPairingFile: try file())
        var state = try #require(store.load())
        state.records.append(CertificateSample.record("com.mine", days: 50))
        state.account = Sample.account
        state.lastSigner = .appleID
        try store.save(state)
        try store.write(Data("old key".utf8), to: makeFolder(store.appleID).appending(path: "certificate-abc"))
        try store.updatePhoneState { $0.installs = [CertificateSample.record("com.mine", days: 50)] }

        let transfer = PhoneTransfer(createdAt: Sample.now, deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account,
                                     records: [Sample.record(Sample.ownID, days: 6)])
        let folder = try makeFolder(store.transfer.appending(path: "AppleID"))
        try Data("mac key".utf8).write(to: folder.appending(path: "certificate-abc"))
        try PhoneTransferCoding.encode(transfer).write(to: store.transfer.appending(path: PhoneTransfer.fileName))
        let merged = try #require(try store.importTransfer())
        #expect(Set(merged.records.map(\.bundleIdentifier)) == [Sample.ownID, "com.mine"] && merged.lastSigner == .appleID)
        #expect(merged.records.first { $0.bundleIdentifier == "com.mine" }?.mode == .certificate)
        #expect(store.exists(store.pairing))
        #expect(try keys() == ["mac key", "old key"])
    }

    private func makeFolder(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func keys() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: store.appleID, includingPropertiesForKeys: nil)
            .map { try String(contentsOf: $0, encoding: .utf8) }.sorted()
    }
}
