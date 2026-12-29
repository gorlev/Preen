// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation
import Testing
@testable import Preen

/// Preen on the phone replacing itself.
@MainActor
struct PreenUpdateTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private static let old = PhoneAppRelease(version: "0.6", build: "")
    private static let new = PhoneAppRelease(version: "0.7", build: "")
    private static let app = SignedPhoneApp(release: new, downloadURL: URL(string: "https://example.com/Preen.ipa")!,
                                            minOSVersion: "17.4", signature: "good")

    private final class Quits { var count = 0 }

    private func model(running: PhoneAppRelease = old, file: String = "0.7", signature: String = "good",
                       quits: Quits = Quits(), at date: @autoclosure @escaping @Sendable () -> Date = Sample.now) async throws -> PhoneModel {
        if store.load() == nil {
            let records = [Sample.ownID, "com.example.app.TEAM"].map { Sample.record($0, days: 2) }
            var state = LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account, records: records)
            state.publishedApp = Self.app
            try store.save(state)
            try Data().write(to: store.pairing)
        }
        backend.installed = [Sample.ownID, "com.example.app.TEAM"].map(Sample.deviceApp)
        backend.now = Sample.now
        let tools = InstallTools(
            download: { _, to, _ in try FileManager.default.copyItem(at: SampleArchive.ipa("com.preen.mobile", version: file), to: to) },
            sign: { _, output, _, _ in try Data("signed".utf8).write(to: output) }, metadata: { _ in nil }, freeSpace: { nil })
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: date, tools: tools, systemVersion: "17.4", running: running,
                               isPreenGenuine: { _, found in found == signature }, quit: { quits.count += 1 })
        await model.activate()
        return model
    }

    private func preen(_ model: PhoneModel) throws -> ManagedApp { try #require(model.apps.first { $0.isPreen }) }

    @Test func updatesItselfAndNotesItAfterTheRestart() async throws {
        let quits = Quits()
        let model = try await model(quits: quits)
        #expect(model.updatableApps.map(\.isPreen) == [true])
        model.offerUpdate(for: try preen(model).id)
        #expect(model.incoming?.preen == Self.app && model.incoming?.blocker == nil)
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.replacements == 1 && quits.count == 1)
        // Never through the way other apps take, which would wait for iOS.
        #expect(backend.installedIDs.isEmpty)
        #expect(store.load()?.preenInstall?.release == Self.new)
        #expect(store.loadPhoneState().installs == nil)

        let next = try await self.model(running: Self.new)
        #expect(next.updatedPreen == "0.7" && next.installProblem == nil && next.preenUpdate == nil)
        #expect(store.load()?.preenInstall == nil)
        let sent = try #require(store.loadPhoneState().installs?.first)
        #expect(sent.bundleIdentifier == Sample.ownID && sent.installedVersion == "0.7")
        #expect(next.apps.filter(\.isPreen).count == 1)
    }

    @Test func saysWhenTheOldOneStillRuns() async throws {
        let first = try await model()
        first.offerUpdate(for: try preen(first).id)
        await first.installIncoming()
        // iOS may still be at it.
        let soon = try await model(at: Sample.now.addingTimeInterval(20))
        #expect(soon.installProblem == nil && store.load()?.preenInstall != nil)
        let later = try await model(at: Sample.now.addingTimeInterval(120))
        #expect(later.installProblem?.kind == .preenNotUpdated && store.load()?.preenInstall == nil)
        #expect(later.preenUpdate == .here(Self.app) && store.loadPhoneState().installs == nil)
    }

    @Test func noticesTheFailureWhilePreenStaysOpen() async throws {
        let first = try await model()
        first.offerUpdate(for: try preen(first).id)
        await first.installIncoming()
        let start = Date()
        // Just before the time is up, and running on from there.
        let next = try await model(at: Sample.now.addingTimeInterval(89.5 + Date().timeIntervalSince(start)))
        #expect(next.installProblem == nil && store.load()?.preenInstall != nil)
        for _ in 0..<100 where next.installProblem == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(next.installProblem?.kind == .preenNotUpdated && store.load()?.preenInstall == nil)
    }

    @Test func keepsTheRecordOfTheMacThatInstalledItSince() async throws {
        let first = try await model()
        first.offerUpdate(for: try preen(first).id)
        await first.installIncoming()
        var state = try #require(store.load())
        let index = try #require(state.records.firstIndex { $0.bundleIdentifier == Sample.ownID })
        let date = Sample.now.addingTimeInterval(600)
        (state.records[index].installedVersion, state.records[index].installedAt) = ("0.7", date)
        try store.save(state)

        let next = try await model(running: Self.new, at: date)
        #expect(next.installProblem == nil && store.load()?.preenInstall == nil)
        #expect(try preen(next).record.installedAt == date && store.loadPhoneState().installs == nil)
    }

    /// Else the Mac puts its older copy back.
    @Test func tellsTheMacOfAnInstallNobodyNoted() async throws {
        let first = try await model()
        var state = try #require(first.state)
        let index = try #require(state.records.firstIndex { $0.bundleIdentifier == Sample.ownID })
        state.records[index].installedVersion = "0.6"
        try store.save(state)
        _ = try await model()
        #expect(store.loadPhoneState().installs == nil)

        let date = Sample.now.addingTimeInterval(60)
        let next = try await model(running: Self.new, at: date)
        #expect(next.updatedPreen == "0.7" && next.problem == nil)
        let sent = try #require(store.loadPhoneState().installs?.first)
        #expect(sent.bundleIdentifier == Sample.ownID && sent.installedVersion == "0.7" && sent.installedAt == date)
        #expect(try await model(running: Self.new, at: date).updatedPreen == nil)
    }

    @Test(arguments: [("0.7", "other"), ("0.6", "good"), ("0.5", "good")])
    func refusesAnotherFile(file: String, signature: String) async throws {
        let quits = Quits()
        let model = try await model(file: file, signature: signature, quits: quits)
        model.offerUpdate(for: try preen(model).id)
        await model.installIncoming()
        #expect(model.installProblem?.kind == .notFromPreen)
        #expect(backend.replacements == 0 && backend.provisionRequests.isEmpty && quits.count == 0)
        #expect(store.load()?.preenInstall == nil)
    }

    @Test func staysWhenIOSRefuses() async throws {
        let quits = Quits()
        let model = try await model(quits: quits)
        backend.installError = PhoneProblem(.installRefused)
        model.offerUpdate(for: try preen(model).id)
        await model.installIncoming()
        #expect(model.installProblem?.kind == .installRefused && quits.count == 0)
        #expect(store.load()?.preenInstall == nil && model.incoming != nil)
    }

    @Test func updatingAllAsksBeforePreen() async throws {
        let model = try await model()
        await model.updateAll()
        #expect(backend.replacements == 0 && model.incoming?.preen != nil)
    }

    @Test func aFileOfPreenIsStillRefused() async throws {
        let model = try await model()
        await model.open(file: try SampleArchive.ipa("com.preen.mobile", version: "0.7"))
        #expect(model.incoming?.refusal?.kind == .isPreen)
    }

    @Test func choosesTheNewestWay() throws {
        func update(_ mac: String?, _ app: SignedPhoneApp?) -> PreenUpdate? {
            PreenUpdate(running: Self.old, onMac: mac.map { .init(version: $0, build: "") }, published: "0.7", app: app)
        }
        #expect(update(nil, Self.app) == .here(Self.app))
        #expect(update("0.7", Self.app) == .here(Self.app))
        #expect(update("0.8", Self.app) == .onMac)
        #expect(update("0.7", nil) == .onMac)
        #expect(update(nil, nil) == .published("0.7"))
    }

    @Test func leavesItToTheMacWhenItCannotSign() async throws {
        let model = try await model()
        let own = try preen(model)
        var app = own
        #expect(model.preenUpdate(of: app, in: model.state) == .here(Self.app))
        app.record.mode = .certificate
        #expect(model.preenUpdate(of: app, in: model.state) == nil)
        var state = model.state
        state?.publishedApp?.minOSVersion = "18"
        #expect(model.preenUpdate(of: own, in: state) == nil)
    }

    @Test func readsTheSourceFile() throws {
        let json = """
            {"name": "Preen", "identifier": "com.preen.source", "apps": [
              {"name": "Other", "bundleIdentifier": "com.other", "versions": [{"version": "9", "buildVersion": "1",
                "downloadURL": "https://example.com/o.ipa", "edSignature": "x"}]},
              {"name": "Preen", "bundleIdentifier": "com.preen.mobile", "versions": [
                {"version": "0.9", "buildVersion": "1", "downloadURL": "https://example.com/9.ipa"},
                {"version": "0.8", "buildVersion": "1", "downloadURL": "http://example.com/8.ipa", "edSignature": "x"},
                {"version": "0.7", "buildVersion": "2", "downloadURL": "https://example.com/7b.ipa", "edSignature": "b", "size": 12},
                {"version": "0.7", "buildVersion": "1", "downloadURL": "https://example.com/7a.ipa", "edSignature": "a"}]}]}
            """
        let found = try #require(PhoneAppFeed.newest(in: Data(json.utf8)))
        #expect(found.release == PhoneAppRelease(version: "0.7", build: "2") && found.signature == "b" && found.size == 12)
        #expect(PhoneAppFeed.newest(in: Data("<html>".utf8)) == nil)
    }

    @Test func checksTheSignature() throws {
        let key = Curve25519.Signing.PrivateKey(), file = try SampleArchive.ipa()
        let signature = try key.signature(for: Data(contentsOf: file)).base64EncodedString()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        #expect(PhoneAppFeed.isSigned(file, by: signature, key: publicKey))
        #expect(!PhoneAppFeed.isSigned(file, by: signature))
        #expect(!PhoneAppFeed.isSigned(file, by: "", key: publicKey))
        try Data("changed".utf8).write(to: file)
        #expect(!PhoneAppFeed.isSigned(file, by: signature, key: publicKey))
    }
}
