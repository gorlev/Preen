// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@MainActor
struct InstallTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private let link = URL(string: "https://example.com/app.ipa")!

    /// Preen and an app from a source with 2 days left.
    private func makeModel(tools: InstallTools? = nil, others: [String] = []) async throws -> PhoneModel {
        let ids = [Sample.ownID, "com.example.app.TEAM"] + others
        let records = ids.map { Sample.record($0, days: 2) }
        var state = LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account, records: records)
        state.origins = [AppOrigin(installedBundleIdentifier: ids[1], bundleIdentifier: "com.example.app",
                                   sourceURL: URL(string: "https://example.com/source.json"), skippedVersion: "3")]
        try store.save(state)
        try Data().write(to: store.pairing)
        backend.installed = ids.map(Sample.deviceApp)
        backend.now = Sample.now
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: { Sample.now }, tools: tools ?? Self.tools(), systemVersion: "17.4")
        await model.activate()
        return model
    }

    nonisolated private static func tools(
        download: @escaping @Sendable (URL, URL) async throws -> Void = { _, to in
            try FileManager.default.copyItem(at: SampleArchive.ipa(), to: to)
        },
        sign: @escaping @Sendable (URL, URL, AppProvision, SigningOptions) throws -> Void = { _, output, _, _ in
            try Data("signed".utf8).write(to: output)
        }, freeSpace: Int64? = nil) -> InstallTools {
        InstallTools(download: { from, to, progress in
            progress(0.5)
            try await download(from, to)
        }, sign: sign, metadata: { _ in nil }, freeSpace: { freeSpace })
    }

    private func leftovers() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("Install-") }
    }

    private func wait(for condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: Opening

    @Test func opensAFileAndSeesWhatItReplaces() async throws {
        let model = try await makeModel()
        let file = try SampleArchive.ipa()
        await model.open(file: file)
        let app = try #require(model.incoming)
        #expect(app.name == "Örnek" && app.version == "2" && app.refusal == nil)
        #expect(app.replaces == model.apps.first { !$0.isPreen }?.id)
        guard case .file(let copy) = app.origin else { Issue.record("not a file"); return }
        #expect(copy != file && FileManager.default.fileExists(atPath: copy.path))
        model.incoming = nil
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func explainsWhyAFileCannotBeInstalled() async throws {
        let model = try await makeModel()
        await model.open(file: try SampleArchive.ipa(isEncrypted: true))
        #expect(model.incoming?.refusal?.kind == .encryptedApp)
        await model.installIncoming()
        #expect(model.installProblem?.kind == .encryptedApp && backend.provisionRequests.isEmpty)
        await model.open(file: try SampleArchive.ipa("com.preen.mobile"))
        #expect(model.incoming?.refusal?.kind == .isPreen)
        await model.open(link: URL(string: "http://example.com/a.ipa")!)
        #expect(model.installProblem?.kind == .insecureLink)
    }

    // MARK: Installing

    @Test func updatesInPlaceAndRemembersIt() async throws {
        let model = try await makeModel()
        let old = try #require(model.apps.first { !$0.isPreen })
        await model.open(file: try SampleArchive.ipa())
        await model.installIncoming()

        #expect(model.installProblem == nil && model.incoming == nil && model.installation == nil && !model.isBusy)
        #expect(backend.provisionRequests.map(\.bundleIdentifier) == ["com.example.app.TEAM"])
        let app = try #require(model.apps.first { !$0.isPreen })
        #expect(app.id == old.id && app.version == "2" && app.expiresAt == Sample.days(7))
        let saved = try #require(store.load())
        #expect(saved.records.count == 2)
        #expect(saved.origins?.count == 1 && saved.origins?.first?.sourceURL != nil && saved.origins?.first?.skippedVersion == "3")
        let install = try #require(store.loadPhoneState().installs?.first)
        #expect(install.id == old.record.id && install.installedVersion == "2" && install.certificateSerial == "AB12")
        #expect(install.applicationIdentifier == "TEAM.com.example.app.TEAM" && install.mode == .appleID)
        #expect(try leftovers().isEmpty)
    }

    /// Two apps with a new version.
    private func modelWithUpdates(tools: InstallTools? = nil) async throws -> PhoneModel {
        let model = try await makeModel(tools: tools, others: ["com.example.other.TEAM"])
        let source = try SourceLoader.parse(Data("""
        {"name": "S", "apps": [
          {"name": "A", "bundleIdentifier": "com.example.app", "versions": [{"version": "2", "downloadURL": "\(link)"}]},
          {"name": "B", "bundleIdentifier": "com.example.other", "versions": [{"version": "2", "downloadURL": "\(link)"}]}]}
        """.utf8), sourceURL: link)
        var updates: [ManagedApp.ID: SourcesModel.Update] = [:]
        for (app, entry) in zip(model.apps.filter { !$0.isPreen }.sorted { $0.record.bundleIdentifier < $1.record.bundleIdentifier }, source.apps) {
            updates[app.id] = .init(app: entry, version: try #require(entry.latest), source: source)
        }
        model.sources.show(sources: [source], updates: updates)
        return model
    }

    @Test func goesBackToAnOlderVersionAndStopsOfferingTheOneItLeft() async throws {
        let model = try await makeModel(tools: Self.tools(download: { _, to in
            try FileManager.default.copyItem(at: SampleArchive.ipa(version: "0.9"), to: to)
        }))
        backend.installedVersion = "0.9"
        let source = try SourceLoader.parse(Data("""
        {"name": "S", "apps": [{"name": "A", "bundleIdentifier": "com.example.app", "versions": [
          {"version": "4", "downloadURL": "\(link)"}, {"version": "1.0", "downloadURL": "\(link)"},
          {"version": "0.9", "downloadURL": "\(link)"}]}]}
        """.utf8), sourceURL: link)
        model.sources.show(sources: [source], updates: [:])
        model.sources.note(.ios, for: link, of: "com.example.app")
        model.findUpdates()
        let old = try #require(model.apps.first { !$0.isPreen })
        #expect(model.sources.updates[old.id]?.version.version == "4")
        #expect(old.hasVersion("1.0") && old.goesBack(to: "0.9") && !old.goesBack(to: "1.0") && !old.goesBack(to: ""))
        #expect(model.storeListing(of: old)?.app.id == source.apps[0].id)

        model.offer(source.apps[0], version: source.apps[0].versions[2], from: source, replacing: old)
        #expect(model.incoming?.replaces == old.id && model.incoming?.blocker == nil)
        await model.installIncoming()

        #expect(model.installProblem == nil && model.incoming == nil)
        let app = try #require(model.apps.first { !$0.isPreen })
        #expect(app.id == old.id && app.version == "0.9" && app.record.installedVersion == "0.9")
        #expect(model.sources.updates.isEmpty && model.skippedVersion(of: app) == "4")
        #expect(try store.loadPhoneState().updateChoices?.first?.skippedVersion == "4")
        model.unskipUpdate(for: app.id)
        #expect(model.sources.updates[app.id]?.version.version == "4")
    }

    @Test func updatesAllAndShowsTheOneThatFailed() async throws {
        // Both links lead to the first app.
        let model = try await modelWithUpdates()
        #expect(model.updatableApps.count == 2)
        await model.updateAll()
        #expect(backend.provisionRequests.map(\.bundleIdentifier) == ["com.example.app.TEAM"])
        #expect(model.incoming?.bundleIdentifier == "com.example.other" && model.installProblem?.kind == .otherFile)
        #expect(!model.isBusy && !model.isUpdatingMore && model.installation == nil)
    }

    @Test func stoppingEndsAllUpdates() async throws {
        let model = try await modelWithUpdates(tools: Self.tools(download: { _, _ in try await Task.sleep(for: .seconds(60)) }))
        let work = Task { await model.updateAll() }
        while model.download == nil { await Task.yield() }
        model.stopInstalling()
        await work.value
        #expect(model.incoming == nil && model.installProblem == nil && !model.isBusy && backend.provisionRequests.isEmpty)
    }

    @Test func installsANewAppFromALink() async throws {
        let model = try await makeModel(tools: Self.tools(download: { _, to in
            try FileManager.default.copyItem(at: SampleArchive.ipa("com.new"), to: to)
        }))
        await model.open(link: link)
        #expect(model.incoming?.name == "app")
        await model.installIncoming()
        #expect(model.installProblem == nil)
        let app = try #require(model.apps.first { $0.record.bundleIdentifier == "com.new.TEAM" })
        #expect(app.name == "Örnek" && app.isRenewable)
        #expect(model.places?.used == 3)
    }

    @Test func aFullPhoneIsNotAskedForAnything() async throws {
        let model = try await makeModel(others: ["com.third.TEAM"])
        await model.open(file: try SampleArchive.ipa("com.new"))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .noPlace && model.incoming != nil)
        #expect(backend.provisionRequests.isEmpty && backend.installedIDs.isEmpty)
    }

    @Test func makesACertificateOnlyWhenTheUserAgrees() async throws {
        let model = try await makeModel()
        backend.provisionError = PhoneProblem(.certificateMissing)
        await model.open(file: try SampleArchive.ipa())
        var work = Task { await model.installIncoming() }
        await wait { model.sheet == .createCertificate }
        model.closeSheet(false)
        await work.value
        #expect(model.installProblem == nil && model.incoming != nil && !model.isBusy)
        #expect(backend.createdFor.isEmpty && backend.installedIDs.isEmpty && store.loadPhoneState().installs == nil)

        work = Task { await model.installIncoming() }
        await wait { model.sheet == .createCertificate }
        model.closeSheet(true)
        await work.value
        #expect(backend.createdFor == ["TEAM"] && backend.installedIDs == ["com.example.app.TEAM"])
        #expect(model.installProblem == nil && model.incoming == nil)
        #expect(try leftovers().isEmpty)
    }

    @Test func saysWhereTheCertificateIsWhenAppleAllowsNoOther() async throws {
        let model = try await makeModel()
        backend.provisionError = PhoneProblem(.certificateMissing)
        backend.createError = PhoneProblem(.apple(.certificateLimit))
        await model.open(file: try SampleArchive.ipa())
        let work = Task { await model.installIncoming() }
        await wait { model.sheet == .createCertificate }
        model.closeSheet(true)
        await work.value
        #expect(model.installProblem?.kind == .certificateElsewhere && backend.installedIDs.isEmpty)
    }

    @Test func refusesADownloadOfAnotherApp() async throws {
        let model = try await makeModel(tools: Self.tools(download: { _, to in
            try FileManager.default.copyItem(at: SampleArchive.ipa("com.other"), to: to)
        }))
        model.incoming = IncomingApp(origin: .download(link, source: nil), name: "A", bundleIdentifier: "com.example.app", version: "2")
        await model.installIncoming()
        #expect(model.installProblem?.kind == .otherFile && backend.provisionRequests.isEmpty)
        #expect(try leftovers().isEmpty)
    }

    @Test func stopsADownload() async throws {
        let model = try await makeModel(tools: Self.tools(download: { _, _ in try await Task.sleep(for: .seconds(60)) }))
        await model.open(link: link)
        let work = Task { await model.installIncoming() }
        await wait { model.installation?.stage == .downloading(0.5) }
        model.stopInstalling()
        await work.value
        #expect(model.installProblem == nil && model.incoming != nil && !model.isBusy && backend.provisionRequests.isEmpty)
        #expect(try leftovers().isEmpty)
    }

    @Test func aLostConnectionIsNotAFailedInstall() async throws {
        let model = try await makeModel()
        backend.installError = PhoneProblem(.device, details: "device socket io failed")
        await model.open(file: try SampleArchive.ipa())
        await model.installIncoming()
        #expect(model.installProblem == nil && store.loadPhoneState().installs?.count == 1)
    }

    @Test func aFailedInstallChangesNothing() async throws {
        let model = try await makeModel()
        backend.installs = false
        await model.open(file: try SampleArchive.ipa())
        await model.installIncoming()
        #expect(model.installProblem?.kind == .notInstalled)
        #expect(store.loadPhoneState().installs == nil && model.incoming != nil)
        #expect(model.apps.first { !$0.isPreen }?.version == "1")
    }

    @Test func needsRoom() async throws {
        let model = try await makeModel(tools: Self.tools(freeSpace: 300_000))
        await model.open(file: try SampleArchive.ipa())
        await model.installIncoming()
        #expect(model.installProblem?.kind == .noSpace && backend.provisionRequests.isEmpty)
    }

    @Test func theKeyIsGoneWhenTheAppIsInstalled() async throws {
        final class Seen: @unchecked Sendable { var folder: URL? }
        let seen = Seen()
        let model = try await makeModel(tools: Self.tools(sign: { _, output, provision, _ in
            seen.folder = provision.p12URL.deletingLastPathComponent()
            try Data("key".utf8).write(to: provision.p12URL)
            throw PhoneProblem(.signing)
        }))
        await model.open(file: try SampleArchive.ipa())
        await model.installIncoming()
        #expect(model.installProblem?.kind == .signing)
        let folder = try #require(seen.folder)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: Removing

    @Test func removesAnApp() async throws {
        let model = try await makeModel()
        let app = try #require(model.apps.first { !$0.isPreen })
        await model.uninstall(app.id)
        #expect(backend.removedApps == ["com.example.app.TEAM"] && model.installProblem == nil && !model.isBusy)
        #expect(model.apps.map(\.isPreen) == [true] && model.places?.used == 1)
        #expect(store.load()?.records.count == 1 && store.load()?.origins == [])
        #expect(store.loadPhoneState().removed == ["com.example.app.TEAM"])
    }

    @Test func neverRemovesPreen() async throws {
        let model = try await makeModel()
        await model.uninstall(try #require(model.apps.first(where: \.isPreen)).id)
        #expect(backend.removedApps.isEmpty && model.installProblem?.kind == .isPreen)
    }
}
