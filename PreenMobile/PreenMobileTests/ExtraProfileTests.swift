// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Profiles for extensions next to the one of a certificate. How one is chosen
/// is tested with the Mac app.
@MainActor
struct ExtraProfileTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private let passwords = PasswordStore(service: "tests.\(UUID().uuidString)")
    private let signed = SignedWith()

    /// What the last app was signed with.
    private final class SignedWith: @unchecked Sendable { var provision: AppProvision? }

    private func makeModel(records: [InstallRecord] = []) async throws -> PhoneModel {
        let all = [Sample.record(Sample.ownID, days: 5)] + records
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: nil, records: all))
        try Data().write(to: store.pairing)
        backend.now = Sample.now
        backend.installed = all.map { record in
            var app = Sample.deviceApp(record.bundleIdentifier)
            app.applicationIdentifier = record.applicationIdentifier
            return app
        }
        let signed = signed
        let tools = InstallTools(download: { _, _, _ in }, sign: { _, output, provision, _ in
            signed.provision = provision
            try Data("signed".utf8).write(to: output)
        }, metadata: { _ in nil }, freeSpace: { nil })
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: { Sample.now }, tools: tools, systemVersion: "17.4", passwords: passwords)
        await model.activate()
        return model
    }

    /// With a certificate for `com.new` alone.
    private func modelWithCertificate(records: [InstallRecord] = []) async throws -> (PhoneModel, PhoneCertificate.ID) {
        let model = try await makeModel(records: records)
        try await model.addCertificate(p12: CertificateSample.p12, password: CertificateSample.password,
                                       profile: CertificateSample.profile("com.new"))
        return (model, try #require(model.certificates.first).id)
    }

    private func problem(_ body: () async throws -> Void) async -> CertificateProblem? {
        do { try await body() } catch {
            if case .certificate(let problem) = PhoneProblem.from(error).kind { return problem }
            Issue.record("\(error)")
        }
        return nil
    }

    private func info(_ id: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": "E"], format: .xml, options: 0)
    }

    // MARK: Storing

    @Test func refusesWhatDoesNotFit() async throws {
        let (model, id) = try await modelWithCertificate()
        typealias S = CertificateSample
        func add(_ profile: Data) async -> CertificateProblem? { await problem { try await model.addExtraProfile(profile, to: id) } }
        #expect(await add(Data("no".utf8)) == .profileUnreadable)
        #expect(await add(S.profile("com.new.w", days: -1)) == .profileExpired)
        #expect(await add(S.profile("com.new.w", for: S.other)) == .otherCertificate)
        #expect(await add(S.profile("com.new.w", devices: ["OTHER"])) == .otherPhone)
        #expect(await add(S.profile("com.new.w", platforms: ["tvOS"])) == .otherPlatform)
        #expect(await add(S.profile("com.new")) == .mainAppID)
        #expect(model.certificates[0].extraProfiles == nil)
        #expect(await add(S.profile("com.new.w", days: 100)) == nil)
        #expect(await add(S.profile("com.new.w", days: 50)) == .older)

        let main = try SigningMaterial.profile(S.profile("com.new"))
        var other = try SigningMaterial.profile(S.profile("com.new.w"))
        other.teamIdentifier = "ELSE"
        let identity = try SigningMaterial.checkedIdentity(in: S.p12, password: S.password)
        #expect(await problem {
            _ = try CertificateRules.extraProfile(other, for: identity, main: main, udid: "PHONE", now: Sample.now)
        } == .otherTeam)
    }

    @Test func filesComeAndGoWithTheirProfile() async throws {
        let (model, id) = try await modelWithCertificate()
        func file(_ profile: ExtraProfile) -> URL { model.certificateStore.profile(of: profile.id) }
        try await model.addExtraProfile(CertificateSample.profile("com.new.w", days: 50), to: id)
        let old = try #require(model.certificates[0].extraProfiles?.first)
        #expect(store.exists(file(old)))
        try await model.addExtraProfile(CertificateSample.profile("com.new.w", days: 100), to: id)
        let new = try #require(model.certificates[0].extraProfiles?.first)
        #expect(model.certificates[0].extraProfiles?.count == 1 && !store.exists(file(old)) && store.exists(file(new)))

        // A later main profile keeps it, though the entry is a new one.
        let replaced = try await model.replaceProfile(of: id, with: CertificateSample.profile("com.new", days: 250))
        #expect(replaced != id && model.certificates[0].extraProfiles == [new] && store.exists(file(new)))
        #expect(model.certificateStore.load() == model.certificates)

        try await model.addExtraProfile(CertificateSample.profile("com.new.s"), to: replaced)
        model.removeExtraProfile(new, from: replaced)
        let left = try #require(model.certificates[0].extraProfiles?.first)
        #expect(left.appID == "com.new.s" && !store.exists(file(new)) && store.exists(file(left)))
        model.removeCertificate(replaced)
        #expect(!store.exists(file(left)))
    }

    @Test func readsCertificatesOfEarlierVersions() throws {
        let old = #"[{"id":"11111111-1111-1111-1111-111111111111","name":"Old","commonName":"C","serial":"AB12","applicationIdentifier":"TEAM.*","profileExpiresAt":"2027-05-01T00:00:00Z","certificateExpiresAt":"2027-06-01T00:00:00Z"}]"#
        let certificates = try PhoneTransferCoding.decode([PhoneCertificate].self, from: Data(old.utf8))
        #expect(certificates[0].extraProfiles == nil && certificates[0].appID == "*")
        #expect(!String(decoding: try PhoneTransferCoding.encode(certificates), as: UTF8.self).contains("extraProfiles"))
    }

    // MARK: From the Mac

    private func leave(_ profile: Data, extras: [Data]?) throws {
        let item = PhoneTransfer.Certificates.Item(p12: CertificateSample.p12, password: CertificateSample.password,
                                                   profile: profile, extraProfiles: extras)
        let transfer = PhoneTransfer(createdAt: Sample.now, deviceUDID: "PHONE", deviceName: "iPhone", account: nil,
                                     records: [Sample.record(Sample.ownID, days: 5)],
                                     certificates: .init(request: UUID(), items: [item]))
        try FileManager.default.createDirectory(at: store.transfer, withIntermediateDirectories: true)
        try PhoneTransferCoding.encode(transfer).write(to: store.transfer.appending(path: PhoneTransfer.fileName))
    }

    @Test func takesThemFromTheMac() async throws {
        let model = try await makeModel()
        func extras() -> [String] { (model.certificates.first?.extraProfiles ?? []).map(\.appID).sorted() }
        try leave(CertificateSample.profile("com.new", days: 100), extras: [CertificateSample.profile("com.new.w", days: 100)])
        await model.activate()
        #expect(extras() == ["com.new.w"] && model.problem == nil)
        let first = try #require(model.certificates.first)

        // The same certificate again brings only what is new.
        try leave(CertificateSample.profile("com.new", days: 100),
                  extras: [CertificateSample.profile("com.new.w", days: 50), CertificateSample.profile("com.new.s")])
        await model.activate()
        #expect(extras() == ["com.new.s", "com.new.w"] && model.certificates[0].id == first.id && model.problem == nil)
        #expect(model.certificates[0].extraProfiles?.first == first.extraProfiles?.first)

        // An earlier Mac sends none, which takes none away.
        try leave(CertificateSample.profile("com.new", days: 200), extras: nil)
        await model.activate()
        #expect(extras() == ["com.new.s", "com.new.w"] && model.certificates[0].id != first.id)
        #expect(model.certificates[0].extraProfiles?.allSatisfy { store.exists(model.certificateStore.profile(of: $0.id)) } == true)
    }

    @Test func aBadOneDoesNotKeepTheOthersOut() async throws {
        let model = try await makeModel()
        try leave(CertificateSample.profile("com.new"), extras: [Data("no".utf8), CertificateSample.profile("com.new.w")])
        await model.activate()
        #expect(model.certificates.first?.extraProfiles?.map(\.appID) == ["com.new.w"] && model.problem != nil)
    }

    // MARK: Installing and renewing

    @Test func signsExtensionsWithTheirOwnProfile() async throws {
        let (model, id) = try await modelWithCertificate()
        try await model.addExtraProfile(CertificateSample.profile("com.new.w", days: 90), to: id)
        // The app gets the profile's bundle id, and its widget moves with it.
        await model.open(file: try SampleArchive.ipa("org.old", extra: [
            .init(name: "Payload/App.app/PlugIns/W.appex/Info.plist", data: info("org.old.w")),
            .init(name: "Payload/App.app/PlugIns/S.appex/Info.plist", data: info("org.old.s")),
        ]))
        backend.installsWithoutApple = AppProvision(
            p12URL: store.root, p12Password: "", profileURL: store.root, bundleIdentifier: "com.new",
            applicationIdentifier: "TEAM.com.new", certificateSerial: "AB12", certificateSerials: ["AB12"], expiresAt: Sample.days(200))
        await model.installIncoming()
        #expect(model.installProblem == nil)
        let provision = try #require(signed.provision)
        let extra = try #require(model.certificates[0].extraProfiles?.first)
        #expect(provision.extensions.map(\.bundleIdentifier) == ["com.new.w"])
        #expect(provision.extensions.first?.fileURL == model.certificateStore.profile(of: extra.id))
        let record = try #require(store.loadPhoneState().installs?.first)
        #expect(record.extensionIdentifiers == ["com.new.w": "TEAM.com.new.w"] && record.expiresAt == Sample.days(90))
        #expect(model.apps.first { $0.record.bundleIdentifier == "com.new" }?.expiresAt == Sample.days(90))
    }

    private func app(days: Double) -> InstallRecord {
        var record = CertificateSample.record("com.new", appID: "com.new", days: days)
        record.extensionIdentifiers = ["com.new.w": "TEAM.com.new.w"]
        return record
    }

    @Test func renewsWithAllItsProfiles() async throws {
        let (model, id) = try await modelWithCertificate(records: [app(days: 30)])
        let app = try #require(model.apps.first { !$0.isPreen })
        func renewal() -> ManagedApp.Renewal? { model.apps.first { $0.id == app.id }?.renewal }
        // The certificate's own profile lasts longer, but is not enough.
        #expect(renewal() == .needsProfile)
        try await model.addExtraProfile(CertificateSample.profile("com.new.w", days: 30), to: id)
        #expect(renewal() == .needsProfile)
        try await model.addExtraProfile(CertificateSample.profile("com.new.w", days: 90), to: id)
        #expect(renewal() == .here)

        let extra = try #require(model.certificates[0].extraProfiles?.first)
        let files = [extra.id, id].map(model.certificateStore.profile)
        backend.profileFiles[files[0].path] = .init(applicationIdentifier: "TEAM.com.new.w", expiresAt: Sample.days(90), certificateSerials: ["AB12"])
        backend.profileFiles[files[1].path] = .init(applicationIdentifier: "TEAM.com.new", expiresAt: Sample.days(200), certificateSerials: ["AB12"])
        await model.renew(only: app.id)
        #expect(backend.installedFiles == files && model.summary == .init(renewed: 1, failed: 0))
        #expect(model.apps.first { $0.id == app.id }?.expiresAt == Sample.days(90))
    }

    @Test func theFirstProfileToEndCounts() {
        func expiry(_ profiles: [(String, Double)], certificates: [PhoneCertificate]) -> Date? {
            RenewalRules.apps(from: [app(days: 30)], installed: [], profiles: profiles.map {
                InstalledProfile(applicationIdentifier: "TEAM.\($0)", expiresAt: Sample.days($1), certificateSerials: ["AB12"])
            }, certificates: certificates, ownBundleIdentifier: Sample.ownID)[0].expiresAt
        }
        for certificates in [[], [CertificateSample.certificate("com.new")]] {
            #expect(expiry([("com.new", 200), ("com.new.w", 60)], certificates: certificates) == Sample.days(60))
            #expect(expiry([("com.new", 50), ("com.new.w", 60)], certificates: certificates) == Sample.days(50))
            // What was noted stays while a profile cannot be seen.
            #expect(expiry([("com.new", 200)], certificates: certificates) == Sample.days(30))
        }
    }

    /// Signs a real app with the library the app uses.
    @Test func theSignedExtensionHoldsItsProfile() throws {
        let binary = try Data(contentsOf: #require(Bundle.main.executableURL))
        let ipa = try SampleArchive.ipa("org.old", binary: binary, extra: [
            .init(name: "Payload/App.app/PlugIns/W.appex/Info.plist", data: info("org.old.w")),
            .init(name: "Payload/App.app/PlugIns/W.appex/E", data: binary, isDeflated: true),
        ])
        let folder = ipa.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (main, extra) = (CertificateSample.profile("com.new"), CertificateSample.profile("com.new.w"))
        let (p12, profile, widget, output) = (folder.appending(path: "a.p12"), folder.appending(path: "a.mobileprovision"),
                                              folder.appending(path: "w.mobileprovision"), folder.appending(path: "signed.ipa"))
        try CertificateSample.p12.write(to: p12)
        try main.write(to: profile)
        try extra.write(to: widget)
        let id = try #require(AppCapabilities.extensionIdentifiers(in: ipa, signedAs: "com.new").first)
        let provision = AppProvision(p12URL: p12, p12Password: CertificateSample.password, profileURL: profile,
                                     bundleIdentifier: "com.new", applicationIdentifier: "TEAM.com.new",
                                     certificateSerial: "AB12", certificateSerials: ["AB12"],
                                     extensions: [.init(bundleIdentifier: id, fileURL: widget, applicationIdentifier: nil, certificateSerials: [])])
        try PhoneSigner.sign(ipa, to: output, with: provision, options: .none)

        let zip = try ZipFile(url: output)
        func read(_ name: String) throws -> Data { try zip.read(#require(zip.entries.first { $0.name == name }), upTo: 1 << 20) }
        #expect(try read("Payload/App.app/PlugIns/W.appex/embedded.mobileprovision") == extra)
        #expect(try read("Payload/App.app/embedded.mobileprovision") == main)
        func identifier(_ name: String) throws -> String? {
            var reader = EntitlementReader()
            try zip.stream(#require(zip.entries.first { $0.name == name })) { reader.take($0) }
            return reader.entitlements["application-identifier"] as? String
        }
        #expect(try identifier("Payload/App.app/PlugIns/W.appex/E") == "TEAM.com.new.w")
        #expect(try identifier("Payload/App.app/App") == "TEAM.com.new")
    }
}
