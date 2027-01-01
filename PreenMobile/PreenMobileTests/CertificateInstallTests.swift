// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Certificates in the model: storing, installing, renewing.
@MainActor
struct CertificateInstallTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private let passwords = PasswordStore(service: "tests.\(UUID().uuidString)")

    private func makeModel(records: [InstallRecord] = [], account: PhoneTransfer.Account? = nil) async throws -> PhoneModel {
        let all = [Sample.record(Sample.ownID, days: 5)] + records
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: account, records: all))
        try Data().write(to: store.pairing)
        backend.now = Sample.now
        backend.installed = all.map { record in
            var app = Sample.deviceApp(record.bundleIdentifier)
            app.applicationIdentifier = record.applicationIdentifier
            return app
        }
        let model = startedModel()
        await model.activate()
        return model
    }

    /// Before it has loaded anything.
    private func startedModel() -> PhoneModel {
        let tools = InstallTools(download: { _, _, _ in }, sign: { _, output, _, _ in try Data("signed".utf8).write(to: output) },
                                 metadata: { _ in nil }, freeSpace: { nil })
        return PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                          now: { Sample.now }, tools: tools, systemVersion: "17.4", passwords: passwords)
    }

    private func add(_ profile: Data = CertificateSample.profile(), to model: PhoneModel) async throws {
        try await model.addCertificate(p12: CertificateSample.p12, password: CertificateSample.password, profile: profile)
    }

    private func mode(of file: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    }

    private func choices(in model: PhoneModel) -> [SigningChoice] { model.incoming.map(model.signingChoices) ?? [] }

    /// Answers `installApp` with what the certificate signed.
    private func expectInstall(_ bundleID: String, appID: String = "*") {
        backend.installsWithoutApple = AppProvision(
            p12URL: store.root, p12Password: "", profileURL: store.root, bundleIdentifier: bundleID,
            applicationIdentifier: "TEAM.\(appID)", certificateSerial: "AB12", certificateSerials: ["AB12"], expiresAt: Sample.days(200))
    }

    // MARK: Storing

    @Test func keepsFilesPrivateAndRemovesThem() async throws {
        let model = try await makeModel()
        try await add(to: model)
        let certificate = try #require(model.certificates.first)
        let files = [model.certificateStore.p12(of: certificate.id), model.certificateStore.profile(of: certificate.id)]
        #expect(try files.map(mode) == [0o600, 0o600])
        #expect(try mode(of: files[0].deletingLastPathComponent()) == 0o700)
        #expect(passwords.password(for: certificate.id) == CertificateSample.password)
        let list = try String(contentsOf: files[0].deletingLastPathComponent().appending(path: "certificates.json"), encoding: .utf8)
        #expect(!list.contains(CertificateSample.password))
        #expect(model.certificateStore.load() == model.certificates)

        model.removeCertificate(certificate.id)
        #expect(model.certificates.isEmpty && passwords.password(for: certificate.id) == nil)
        #expect(files.allSatisfy { !store.exists($0) })

        try await add(to: model)
        let again = try #require(model.certificates.first)
        await model.removeData()
        #expect(model.certificates.isEmpty && passwords.password(for: again.id) == nil && !store.exists(store.root))
    }

    @Test func aLaterProfileReplacesTheOldOne() async throws {
        let model = try await makeModel()
        try await add(CertificateSample.profile(days: 100), to: model)
        let old = try #require(model.certificates.first)
        let new = try await model.replaceProfile(of: old.id, with: CertificateSample.profile(days: 200))
        #expect(model.certificates.map(\.id) == [new] && model.certificates[0].expiresAt == Sample.days(200))
        #expect(!store.exists(model.certificateStore.p12(of: old.id)) && passwords.password(for: old.id) == nil)
        await #expect { try await add(CertificateSample.profile(days: 150), to: model) } throws: {
            PhoneProblem.from($0).kind == .certificate(.older)
        }
        await #expect { _ = try await model.replaceProfile(of: new, with: CertificateSample.profile("com.a", days: 250)) } throws: {
            PhoneProblem.from($0).kind == .certificate(.otherAppID)
        }
        // For another App ID it is an entry of its own.
        try await add(CertificateSample.profile("com.a", days: 150), to: model)
        #expect(model.certificates.count == 2)
    }

    // MARK: Installing

    @Test func installsWithoutAnAppleID() async throws {
        let model = try await makeModel()
        try await add(to: model)
        let certificate = try #require(model.certificates.first)
        await model.open(file: try SampleArchive.ipa("com.new"))
        #expect(model.incoming?.signer == .certificate(certificate.id) && choices(in: model).count == 1)
        expectInstall("com.new")
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.provisionRequests.isEmpty && model.sheet == nil)
        let app = try #require(model.apps.first { $0.record.bundleIdentifier == "com.new" })
        #expect(app.renewal == .needsProfile && app.expiresAt == Sample.days(200))
        let record = try #require(store.loadPhoneState().installs?.first)
        #expect(record.mode == .certificate && record.certificateID == nil && record.certificateSerial == "AB12")
        #expect(record.applicationIdentifier == "TEAM.*" && record.certificateName == "Test Profile")
        #expect(store.exists(model.certificateStore.p12(of: certificate.id)))
    }

    @Test func aFileThatStartsPreenIsSignedWithWhatIsThere() async throws {
        try await add(to: try await makeModel())
        let model = startedModel()
        await model.open(file: try SampleArchive.ipa("com.new"))
        #expect(model.incoming?.signer == .appleID)
        // No Wi-Fi, so that nothing but the stored state can correct it.
        backend.interfaceList = []
        await model.activate()
        let certificate = try #require(model.certificates.first)
        #expect(model.phase == .ready && model.incoming?.signer == .certificate(certificate.id))
    }

    /// Leaves what the Mac sends.
    private func leave(_ items: [PhoneTransfer.Certificates.Item], request: UUID) throws {
        let transfer = PhoneTransfer(createdAt: Sample.now, deviceUDID: "PHONE", deviceName: "iPhone", account: nil,
                                     records: [Sample.record(Sample.ownID, days: 5)],
                                     certificates: .init(request: request, items: items))
        try FileManager.default.createDirectory(at: store.transfer, withIntermediateDirectories: true)
        try PhoneTransferCoding.encode(transfer).write(to: store.transfer.appending(path: PhoneTransfer.fileName))
    }

    private func item(days: Double = 200, password: String = CertificateSample.password) -> PhoneTransfer.Certificates.Item {
        .init(p12: CertificateSample.p12, password: password, profile: CertificateSample.profile(days: days))
    }

    @Test func takesCertificatesFromTheMac() async throws {
        let model = try await makeModel()
        let first = UUID()
        try leave([item(days: 100)], request: first)
        await model.activate()
        let old = try #require(model.certificates.first)
        #expect(store.loadPhoneState().certificateRequest == first && !store.exists(store.transfer))
        #expect(passwords.password(for: old.id) == CertificateSample.password)
        #expect(try mode(of: model.certificateStore.p12(of: old.id)) == 0o600)

        // A later profile replaces it, and stays the one chosen last.
        await model.open(file: try SampleArchive.ipa("com.new"))
        model.choose(.certificate(old.id))
        try leave([item(days: 200)], request: UUID())
        await model.activate()
        let new = try #require(model.certificates.first)
        #expect(model.certificates.count == 1 && new.id != old.id && store.load()?.lastSigner == .certificate(new.id))
        #expect(passwords.password(for: old.id) == nil)

        // An earlier one changes nothing, and other transfers keep them.
        try leave([item(days: 100)], request: UUID())
        await model.activate()
        #expect(model.certificates.map(\.id) == [new.id])
    }

    @Test func aCertificateThatCannotBeTakenIsShownOnce() async throws {
        let model = try await makeModel()
        let request = UUID()
        try leave([item(password: "wrong")], request: request)
        await model.activate()
        #expect(model.certificates.isEmpty && model.problem != nil && model.phase == .ready)
        #expect(store.loadPhoneState().certificateRequest == request && !store.exists(store.transfer))
        await model.activate()
        #expect(model.problem == nil)
    }

    /// Has no limit of three apps.
    private let paid = PhoneTransfer.Account(email: "ad@ornek.com", teamID: "TEAM",
                                             teams: [AppleTeam(id: "TEAM", name: "Ad", isFree: false)], hasSession: true)

    @Test func anAppleIDAppStaysOneUnderASharedWildcard() async throws {
        var record = Sample.record("com.example.app", days: 100)
        (record.applicationIdentifier, record.inPlaceAppID) = ("TEAM.*", "*")
        let model = try await makeModel(records: [record, CertificateSample.record("com.c", days: 100)], account: paid)
        try await add(to: model)
        // Makes the certificate the last choice.
        await model.open(file: try SampleArchive.ipa("com.new"))
        model.choose(.certificate(try #require(model.certificates.first).id))
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming?.signer == .appleID && model.incoming?.replaces != nil && model.incoming?.conflict == nil)
    }

    @Test func anUpdateKeepsItsIdentityAndTheChoiceIsRemembered() async throws {
        let model = try await makeModel(records: [CertificateSample.record("com.example.app", days: 100),
                                                  Sample.record("com.b.TEAM", days: 3)], account: paid)
        try await add(to: model)
        let choice = SigningChoice.certificate(try #require(model.certificates.first).id)
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming?.signer == choice && model.incoming?.replaces != nil && model.incoming?.conflict == nil)
        await model.open(file: try SampleArchive.ipa("com.b"))
        #expect(model.incoming?.signer == .appleID && model.incoming?.replaces != nil)
        // Something new: the Apple ID first, then whatever was chosen last.
        await model.open(file: try SampleArchive.ipa("com.new"))
        #expect(model.incoming?.signer == .appleID && choices(in: model).count == 2)
        model.choose(choice)
        await model.open(file: try SampleArchive.ipa("com.newer"))
        #expect(model.incoming?.signer == choice && store.load()?.lastSigner == choice)
    }

    @Test func aFullPhoneStillTakesACertificate() async throws {
        let records = ["a.TEAM", "b.TEAM"].map { Sample.record($0, days: 3) }
        let model = try await makeModel(records: records, account: Sample.account)
        try await add(to: model)
        #expect(model.places?.isFull == true)
        await model.open(file: try SampleArchive.ipa("com.new"))
        #expect(model.incoming?.signer != .appleID && model.incoming?.blocker == nil)
    }

    @Test func aCopyWithAnotherSignatureHasToGoFirst() async throws {
        var other = CertificateSample.record("com.example.app", appID: "com.example.app", days: 100, serial: "CD34")
        other.certificateID = UUID()
        let model = try await makeModel(records: [other])
        try await add(to: model)
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming?.conflict?.kind == .signedDifferently && model.incoming?.replaces != nil)
        await model.installIncoming()
        #expect(model.installProblem?.kind == .signedDifferently && backend.installedIDs.isEmpty)
        await model.uninstall(try #require(model.incoming?.replaces))
        #expect(model.incoming?.conflict == nil && model.incoming?.replaces == nil)
    }

    // MARK: Renewing

    @Test func renewsWithALaterProfileAlone() async throws {
        let model = try await makeModel(records: [CertificateSample.record("com.a", days: 100)])
        try await add(CertificateSample.profile(days: 100), to: model)
        let app = try #require(model.apps.first { !$0.isPreen })
        #expect(model.apps.first { $0.id == app.id }?.renewal == .needsProfile)
        let id = try await model.replaceProfile(of: model.certificates[0].id, with: CertificateSample.profile(days: 200))
        #expect(model.apps.first { $0.id == app.id }?.record.expiresAt == Sample.days(100))
        backend.profileFiles[model.certificateStore.profile(of: id).path] = InstalledProfile(
            applicationIdentifier: "TEAM.*", expiresAt: Sample.days(200), certificateSerials: ["AB12"])
        backend.session = nil
        await model.renew(only: app.id)
        #expect(model.summary == .init(renewed: 1, failed: 0) && backend.requests.isEmpty)
        #expect(model.apps.first { $0.id == app.id }?.expiresAt == Sample.days(200))
        #expect(store.loadRenewals().map(\.bundleIdentifier) == ["com.a"])
    }
}
