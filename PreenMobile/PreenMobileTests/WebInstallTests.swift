// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Installing without Wi-Fi in the model, with a stand-in for iOS that
/// fetches the app from Preen's own server.
@MainActor
struct WebInstallTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private let passwords = PasswordStore(service: "tests.\(UUID().uuidString)")
    private let clock = Clock()
    private let ios = System()
    private static let wifi = [NetworkInterface(name: "en0", address: "192.168.1.20", up: true)]

    private final class Clock: @unchecked Sendable { var now = Sample.now }

    /// What iOS does with the link.
    private final class System: @unchecked Sendable {
        enum Answer { case fetches, declines, refusesLink, fetchesHalf }
        var answer = Answer.fetches
        var manifestError: PhoneProblem?
        private(set) var links: [URL] = []
        private(set) var manifests: [URL] = []
        private(set) var fetched: Data?

        private func values(_ url: URL) -> [String: String] {
            Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        }

        func manifest(_ url: URL) throws -> Data {
            manifests.append(url)
            if let manifestError { throw manifestError }
            let values = values(url)
            return try PropertyListSerialization.data(fromPropertyList: ["items": [[
                "assets": [["kind": "software-package", "url": values["url"]]],
                "metadata": ["bundle-identifier": values["bundle"], "bundle-version": values["version"], "title": values["name"]]]]],
                                                      format: .xml, options: 0)
        }

        func open(_ link: URL) -> Bool {
            links.append(link)
            guard answer != .refusesLink else { return false }
            guard answer != .declines, let manifest = values(link)["url"].flatMap(URL.init(string:)),
                  let package = values(manifest)["url"].flatMap(URL.init(string:)) else { return true }
            let range = answer == .fetchesHalf ? "bytes=0-2" : nil
            Task { fetched = try await Loopback.fetch(package, range: range).body }
            return true
        }
    }

    private func makeModel(account: PhoneTransfer.Account? = nil, records: [InstallRecord] = []) async throws -> PhoneModel {
        let all = [Sample.record(Sample.ownID, days: 5)] + records
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: account, records: all))
        try Data().write(to: store.pairing)
        backend.now = Sample.now
        backend.interfaceList = []
        backend.installed = all.map { record in
            var app = Sample.deviceApp(record.bundleIdentifier)
            app.applicationIdentifier = record.applicationIdentifier
            return app
        }
        let model = startedModel()
        await model.activate()
        return model
    }

    private func startedModel() -> PhoneModel {
        let ios = ios
        let web = WebInstallTools(manifest: { try ios.manifest($0) }, open: { ios.open($0) }, timeToBegin: .milliseconds(600),
                                  timeToContinue: .milliseconds(300), timeToFinish: .zero, pause: .milliseconds(10))
        let tools = InstallTools(download: { _, _, _ in }, sign: { _, output, _, _ in try Data("signed".utf8).write(to: output) },
                                 metadata: { _ in nil }, freeSpace: { nil }, web: web)
        return PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                          now: { [clock] in clock.now }, tools: tools, systemVersion: "17.4", passwords: passwords)
    }

    private func addCertificate(to model: PhoneModel) async throws {
        try await model.addCertificate(p12: CertificateSample.p12, password: CertificateSample.password, profile: CertificateSample.profile())
    }

    /// The phone lists the app, as after an install that worked.
    private func list(_ id: String, version: String) {
        var app = Sample.deviceApp(id)
        (app.version, app.applicationIdentifier) = (version, "TEAM.*")
        backend.installed = backend.installed.filter { $0.bundleIdentifier != id } + [app]
        backend.profileList = [InstalledProfile(applicationIdentifier: "TEAM.*", expiresAt: Sample.days(200), certificateSerials: ["AB12"])]
    }

    private func wait(for condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func managed(_ id: String, in model: PhoneModel) -> ManagedApp? { model.apps.first { $0.record.bundleIdentifier == id } }

    private func old() -> InstallRecord {
        var record = CertificateSample.record("com.new", days: 50)
        record.installedVersion = "1"
        return record
    }

    // MARK: A new app

    @Test func handsANewAppToiOSAndConfirmsItOnWiFi() async throws {
        let model = try await makeModel()
        try await addCertificate(to: model)
        await model.open(file: try SampleArchive.ipa("com.new"))
        #expect(model.installsFromWeb(try #require(model.incoming)))
        await model.installIncoming()

        #expect(model.installProblem?.kind == .webInstallUnconfirmed && model.incoming == nil && model.installation == nil && model.sheet == nil)
        #expect(ios.links.count == 1 && ios.links[0].scheme == "itms-services")
        await wait { ios.fetched != nil }
        #expect(ios.fetched == Data("signed".utf8) && backend.installedIDs.isEmpty)
        let app = try #require(managed("com.new", in: model))
        #expect(app.version == "2" && model.isUnconfirmed(app))
        // The Mac hears of it once it is certain.
        #expect(store.loadPhoneState().installs == nil && store.load()?.webInstalls?.count == 1)

        // Also after a new start, while iOS is still at it.
        backend.interfaceList = Self.wifi
        let next = startedModel()
        await next.activate()
        #expect(managed("com.new", in: next).map(next.isUnconfirmed) == true && store.loadPhoneState().installs == nil)

        list("com.new", version: "2")
        await next.activate()
        let confirmed = try #require(managed("com.new", in: next))
        #expect(!next.isUnconfirmed(confirmed) && confirmed.id == app.id && confirmed.expiresAt == Sample.days(200))
        #expect(store.load()?.webInstalls == nil && store.loadPhoneState().installs?.map(\.bundleIdentifier) == ["com.new"])
    }

    @Test func forgetsANewAppThatNeverCame() async throws {
        let model = try await makeModel()
        try await addCertificate(to: model)
        await model.open(file: try SampleArchive.ipa("com.new"))
        await model.installIncoming()
        backend.interfaceList = Self.wifi
        clock.now = Sample.now.addingTimeInterval(3_600)
        await model.activate()
        #expect(managed("com.new", in: model) == nil && model.apps.count == 1)
        let saved = try #require(store.load())
        #expect(saved.webInstalls == nil && saved.records.count == 1 && saved.origins?.isEmpty != false)
        #expect(store.loadPhoneState().installs == nil)
    }

    // MARK: An update

    @Test func putsTheOldRecordBackWhenAnUpdateDidNotWork() async throws {
        let old = old()
        let model = try await makeModel(records: [old])
        try await addCertificate(to: model)
        await model.open(file: try SampleArchive.ipa("com.new"))
        #expect(model.incoming?.replaces == old.id)
        // Twice: what was known before the first try counts.
        await model.installIncoming()
        await model.open(file: try SampleArchive.ipa("com.new"))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .webInstallUnconfirmed && managed("com.new", in: model)?.record.installedVersion == "2")

        backend.interfaceList = Self.wifi
        clock.now = Sample.now.addingTimeInterval(3_600)
        await model.activate()
        let app = try #require(managed("com.new", in: model))
        #expect(app.id == old.id && app.record.installedVersion == "1" && app.version == "1" && !model.isUnconfirmed(app))
        #expect(store.load()?.records.first { $0.bundleIdentifier == "com.new" }?.expiresAt == old.expiresAt)
        #expect(store.loadPhoneState().installs == nil)
    }

    @Test func aTransferFromTheMacKeepsAnUnconfirmedInstall() async throws {
        let old = old()
        let model = try await makeModel(records: [old])
        try await addCertificate(to: model)
        clock.now = Sample.now.addingTimeInterval(60)
        await model.open(file: try SampleArchive.ipa("com.new"))
        await model.installIncoming()
        var mac = old
        mac.id = UUID()
        let transfer = PhoneTransfer(createdAt: clock.now, deviceUDID: "PHONE", deviceName: "iPhone", account: nil,
                                     records: [Sample.record(Sample.ownID, days: 5), mac])
        var state = TransferMerge.state(from: transfer, known: store.load(), changes: store.loadPhoneState())
        let record = try #require(state.records.first { $0.bundleIdentifier == "com.new" })
        #expect(record.installedVersion == "2" && record.id == mac.id && state.webInstalls?.count == 1)

        let installed = [Sample.deviceApp(Sample.ownID), Sample.deviceApp("com.new")]
        _ = WebInstallRules.settle(&state, installed: installed, profiles: [], ownBundleIdentifier: Sample.ownID,
                                   now: clock.now.addingTimeInterval(3_600))
        let restored = try #require(state.records.first { $0.bundleIdentifier == "com.new" })
        #expect(restored.installedVersion == "1" && restored.id == mac.id && state.webInstalls == nil)
    }

    // MARK: What can go wrong

    @Test func saysWhyItDidNotWork() async throws {
        let model = try await makeModel()
        try await addCertificate(to: model)
        await model.open(file: try SampleArchive.ipa("com.new"))
        func problem(_ answer: System.Answer) async -> PhoneProblem.Kind? {
            ios.answer = answer
            await model.installIncoming()
            #expect(model.incoming != nil && managed("com.new", in: model) == nil && !model.isBusy)
            return model.installProblem?.kind
        }
        #expect(await problem(.refusesLink) == .webInstallFailed)
        #expect(await problem(.declines) == .webInstallNotBegun)
        #expect(await problem(.fetchesHalf) == .webInstallCut)
        let links = ios.links.count
        ios.manifestError = PhoneProblem(.webInstallFailed, details: "manifest: HTTP 500")
        #expect(await problem(.fetches) == .webInstallFailed)
        #expect(ios.links.count == links && store.load()?.webInstalls == nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        #expect(!left.contains { $0.hasPrefix("Install-") })
    }

    @Test func canBeStoppedWhileiOSAsks() async throws {
        let model = try await makeModel()
        try await addCertificate(to: model)
        await model.open(file: try SampleArchive.ipa("com.new"))
        ios.answer = .declines
        let work = Task { await model.installIncoming() }
        await wait { model.installation?.stage == .confirming }
        #expect(model.installation?.stage == .confirming)
        model.stopInstalling()
        await work.value
        #expect(model.installProblem == nil && model.incoming != nil && store.load()?.webInstalls == nil)
    }

    @Test func refusesAVersionTheServiceWouldNotTake() async throws {
        let model = try await makeModel()
        try await addCertificate(to: model)
        await model.open(file: try SampleArchive.ipa("com.new", version: "2 beta"))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .webInstallNotPossible && ios.manifests.isEmpty)
    }

    // MARK: Which way

    @Test func aPaidTeamMayAndAFreeOneWaitsForWiFi() async throws {
        var paid = Sample.account
        paid.teams[0].isFree = false
        backend.session = AppleSession(email: paid.email, teams: paid.teams)
        let model = try await makeModel(account: paid)
        await model.open(file: try SampleArchive.ipa("com.new"))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .webInstallUnconfirmed && ios.links.count == 1)

        model.installProblem = nil
        model.state?.account = Sample.account
        await model.open(file: try SampleArchive.ipa("com.other"))
        #expect(!model.installsFromWeb(try #require(model.incoming)))
        let work = Task { await model.installIncoming() }
        await wait { model.sheet == .wifi }
        #expect(model.sheet == .wifi)
        model.closeSheet(false)
        await work.value
        #expect(model.installProblem?.kind == .noWiFi && ios.links.count == 1)
    }

    @Test func prefersWiFiAndAsksForItWhenNothingWasSaidBefore() async throws {
        let model = try await makeModel()
        try await addCertificate(to: model)
        backend.interfaceList = Self.wifi
        await model.updateWiFi()
        await model.open(file: try SampleArchive.ipa("com.new"))
        #expect(!model.installsFromWeb(try #require(model.incoming)))
        // Wi-Fi goes away unnoticed, so the sheet did not say what is sent.
        backend.interfaceList = []
        let work = Task { await model.installIncoming() }
        await wait { model.sheet == .wifi }
        model.closeSheet(false)
        await work.value
        #expect(model.installProblem?.kind == .noWiFi && ios.manifests.isEmpty)

        // Now it did, but Wi-Fi came back before the tap.
        #expect(model.installsFromWeb(try #require(model.incoming)))
        backend.interfaceList = Self.wifi
        backend.installsWithoutApple = AppProvision(
            p12URL: store.root, p12Password: "", profileURL: store.root, bundleIdentifier: "com.new", applicationIdentifier: "TEAM.*",
            certificateSerial: "AB12", certificateSerials: ["AB12"], expiresAt: Sample.days(200))
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.installedIDs == ["com.new"] && ios.manifests.isEmpty)
        #expect(managed("com.new", in: model).map(model.isUnconfirmed) == false)
    }
}
