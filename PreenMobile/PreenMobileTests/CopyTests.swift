// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Bundle ids and names of second copies.
struct AppCopiesTests {
    private static let team = "A1B2C3D4E5"

    @Test func placesTheNumberBeforeTheTeam() {
        #expect(AppCopies.identifier(of: "com.example.app", number: 2) == "com.example.app.copy2")
        #expect(AppCopies.identifier(of: "com.example.app.\(Self.team)", number: 3) == "com.example.app.copy3.\(Self.team)")
        // A file that was made from a copy.
        #expect(AppCopies.identifier(of: "com.example.app.copy2", number: 3) == "com.example.app.copy3")
        #expect(AppCopies.identifier(of: "com.example.app.copy2.\(Self.team)", number: 3) == "com.example.app.copy3")
        #expect(AppCopies.name(of: "Örnek", number: 2) == "Örnek 2")
    }

    @Test func tellsCopiesFromTheirApp() {
        for id in ["com.example.app.copy2", "com.example.app.copy12.\(Self.team)", "com.example.app.copy2.TEAM", "com.example.app.copy2.\(Self.team).\(Self.team)"] {
            #expect(AppCopies.isCopy(id) && AppCopies.isCopy(id, of: "com.example.app"))
            #expect(AppCopies.isCopy(id, of: "com.Example.app.\(Self.team)"))
            #expect(!AppCopies.isCopy(id, of: "com.example.other") && !AppCopies.isCopy(id, of: "com.example"))
            #expect(AppCopies.original(of: id) == "com.example.app")
            #expect(!UpdateRules.isSameBundle(id, as: "com.example.app"))
        }
        for id in ["com.example.app", "com.example.app.\(Self.team)", "com.example.copy", "com.example.copy1", "com.example.copy02",
                   "com.example.copy2x", "com.example.copy2.widget", "copy2"] {
            #expect(!AppCopies.isCopy(id) && AppCopies.original(of: id) == nil)
        }
        #expect(!AppCopies.isCopy("a.b.copy2", of: "a.b.copy2") && AppCopies.isCopy("a.b.copy3", of: "a.b.copy2"))
    }

    @Test func takesTheFirstFreeNumber() {
        func next(_ installed: [String]) -> Int { AppCopies.nextNumber(for: "com.example.app", among: installed) }
        #expect(next([]) == 2)
        #expect(next(["com.example.app", "com.example.other.copy2"]) == 2)
        #expect(next(["com.example.app.copy2.\(Self.team)", "com.example.app.copy4"]) == 3)
        #expect(next(["com.example.app.copy2", "com.example.app.copy3.OTHER12345"]) == 4)
    }

    @Test func refusesIdsThatGetTooLong() {
        func fits(_ length: Int) -> Bool {
            AppCopies.fits(AppCopies.identifier(of: "a." + String(repeating: "b", count: length - 2), number: 2))
        }
        #expect(fits(155 - 11 - 6) && !fits(155 - 11 - 5))
    }

    @Test func aCopyUnderAWildcardCountsAsThat() {
        func identifier(_ listed: String?, _ noted: String?, _ id: String = "a.b.copy2") -> String? {
            AppCopies.profileIdentifier(listed: listed, noted: noted, bundleIdentifier: id)
        }
        #expect(identifier("TEAM.a.b.copy2", "TEAM.*") == "TEAM.*")
        #expect(identifier("TEAM.a.b.copy2", "TEAM.a.*") == "TEAM.a.*")
        #expect(identifier("OTHER.a.b.copy2", "TEAM.*") == "OTHER.a.b.copy2")
        #expect(identifier("TEAM.a.b.copy2", "TEAM.a.b.copy2") == "TEAM.a.b.copy2")
        #expect(identifier("TEAM.a.b", "TEAM.*", "a.b") == "TEAM.a.b")
        #expect(identifier(nil, "TEAM.*") == nil && identifier("TEAM.a.b.copy2", nil) == "TEAM.a.b.copy2")
    }
}

/// Installing, updating and removing second copies.
@MainActor
struct CopyTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private let passwords = PasswordStore(service: "tests.\(UUID().uuidString)")
    private static let link = URL(string: "https://example.com/app.ipa")!
    private static let address = URL(string: "https://example.com/source.json")!
    private static let app = "com.example.app"
    private static let paid = PhoneTransfer.Account(email: "ad@ornek.com", teamID: "TEAM",
                                                    teams: [AppleTeam(id: "TEAM", name: "Ad", isFree: false)], hasSession: true)

    private func makeModel(_ records: [InstallRecord] = [Sample.record("com.example.app.TEAM", days: 2)], origins: [AppOrigin]? = nil,
                           account: PhoneTransfer.Account? = Sample.account) async throws -> PhoneModel {
        let all = [Sample.record(Sample.ownID, days: 5)] + records
        var state = LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: account, records: all)
        state.origins = origins ?? records.map { AppOrigin(installedBundleIdentifier: $0.bundleIdentifier, bundleIdentifier: Self.app, sourceURL: Self.address) }
        try store.save(state)
        try Data().write(to: store.pairing)
        backend.now = Sample.now
        backend.installed = all.map { record in
            var app = Sample.deviceApp(record.bundleIdentifier)
            app.applicationIdentifier = record.applicationIdentifier
            return app
        }
        let tools = InstallTools(download: { _, to, _ in try FileManager.default.copyItem(at: SampleArchive.ipa(), to: to) },
                                 sign: { _, output, _, _ in try Data("signed".utf8).write(to: output) },
                                 metadata: { _ in nil }, freeSpace: { nil })
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: { Sample.now }, tools: tools, systemVersion: "17.4", passwords: passwords)
        await model.activate()
        return model
    }

    private func installed(_ id: String, in model: PhoneModel) -> ManagedApp? { model.apps.first { $0.record.bundleIdentifier == id } }

    private func copyRecord(_ number: Int = 2, days: Double = 4) -> InstallRecord {
        var record = Sample.record("com.example.app.copy\(number).TEAM", days: days)
        record.options.displayName = "Örnek \(number)"
        record.appName = "Örnek \(number)"
        record.installedVersion = "1"
        return record
    }

    // MARK: With the Apple ID

    @Test func installsNextToTheFirst() async throws {
        let model = try await makeModel()
        let first = try #require(installed("com.example.app.TEAM", in: model))
        await model.open(file: try SampleArchive.ipa())
        var app = try #require(model.incoming)
        #expect(app.replaces == first.id && model.offersCopy(of: app) && model.place(of: app) == .first)

        model.choose(.newCopy)
        app = try #require(model.incoming)
        #expect(app.replaces == nil && app.conflict == nil && app.title == "Örnek 2" && model.place(of: app) == .newCopy)
        await model.installIncoming()

        #expect(model.installProblem == nil && model.incoming == nil)
        #expect(backend.provisionRequests.map(\.bundleIdentifier) == ["com.example.app.copy2.TEAM"])
        #expect(backend.provisionRequests.first?.existingAppID == nil && backend.provisionRequests.first?.appName == "Örnek 2")
        #expect(installed("com.example.app.TEAM", in: model)?.record == first.record)
        let copy = try #require(installed("com.example.app.copy2.TEAM", in: model))
        #expect(copy.name == "Örnek 2" && copy.record.options.displayName == "Örnek 2" && copy.isSignedHere)
        #expect(model.origin(of: copy)?.bundleIdentifier == Self.app)
        #expect(try store.loadPhoneState().installs?.map(\.bundleIdentifier) == ["com.example.app.copy2.TEAM"])
    }

    @Test func turningItOffUpdatesTheFirstAgain() async throws {
        let model = try await makeModel()
        await model.open(file: try SampleArchive.ipa())
        let before = try #require(model.incoming)
        model.choose(.newCopy)
        model.choose(.first)
        #expect(model.incoming == before)
        // What the user typed stays.
        model.choose(.newCopy)
        model.changeOptions { $0.displayName = "İş" }
        #expect(model.incoming?.title == "İş")
        await model.installIncoming()
        #expect(installed("com.example.app.copy2.TEAM", in: model)?.name == "İş")
    }

    @Test func isOnlyOfferedWhereItMakesSense() async throws {
        let model = try await makeModel()
        await model.open(file: try SampleArchive.ipa("com.new"))
        #expect(model.incoming.map(model.offersCopy) == false)
        model.choose(.newCopy)
        #expect(model.incoming?.installsCopy == false)
        await model.open(file: try SampleArchive.ipa(isEncrypted: true))
        #expect(model.incoming.map(model.offersCopy) == false)
        var preen = IncomingApp(origin: .file(store.root), name: "Preen", bundleIdentifier: PhoneTransfer.phoneBundleIdentifier, version: "9")
        preen.requested = model.apps.first(where: \.isPreen)?.id
        #expect(!model.offersCopy(of: preen))
    }

    /// The phone is read again before an install.
    @Test func neverTakesThePlaceOfACopyItDidNotKnow() async throws {
        backend.session = AppleSession(email: "ad@ornek.com", teams: Self.paid.teams)
        let model = try await makeModel(account: Self.paid)
        await model.open(file: try SampleArchive.ipa())
        model.choose(.newCopy)
        #expect(model.incoming?.title == "Örnek 2")
        backend.installed.append(Sample.deviceApp("com.example.app.copy2.TEAM"))
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.provisionRequests.map(\.bundleIdentifier) == ["com.example.app.copy3.TEAM"])
        #expect(installed("com.example.app.copy3.TEAM", in: model)?.name == "Örnek 3")
    }

    @Test func countsThePlaces() async throws {
        let model = try await makeModel([Sample.record("com.example.app.TEAM", days: 2), copyRecord()])
        await model.open(file: try SampleArchive.ipa())
        #expect(model.places?.isFull == true && model.incoming?.replaces != nil)
        model.choose(.newCopy)
        #expect(model.incoming?.replaces == nil)
        await model.installIncoming()
        #expect(model.installProblem?.kind == .noPlace && backend.provisionRequests.isEmpty)
    }

    @Test func numbersGoOnWithAPaidTeam() async throws {
        backend.session = AppleSession(email: "ad@ornek.com", teams: Self.paid.teams)
        let model = try await makeModel([Sample.record("com.example.app.TEAM", days: 2), copyRecord()], account: Self.paid)
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming.map(model.offersNotifications) == true)
        model.changeOptions { $0.signsForNotifications = true }
        model.choose(.newCopy)
        #expect(model.incoming?.title == "Örnek 3" && model.incoming.map(model.offersNotifications) == false)
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.provisionRequests.last?.bundleIdentifier == "com.example.app.copy3.TEAM")
        #expect(installed("com.example.app.copy3.TEAM", in: model)?.record.options.signsForNotifications == false)
    }

    /// The first one shares a paid team's wildcard App ID.
    @Test func aCopyNextToAWildcardAppGetsItsOwnAppID() async throws {
        backend.session = AppleSession(email: "ad@ornek.com", teams: Self.paid.teams)
        var record = Sample.record(Self.app, days: 300)
        record.applicationIdentifier = "TEAM.*"
        let model = try await makeModel([record], account: Self.paid)
        await model.open(file: try SampleArchive.ipa())
        model.choose(.newCopy)
        await model.installIncoming()
        let request = try #require(backend.provisionRequests.first)
        #expect(request.bundleIdentifier == "com.example.app.copy2.TEAM" && request.existingAppID == nil)
        #expect(model.apps.count == 3)
    }

    // MARK: Updates

    private func showSource(in model: PhoneModel) throws -> Source {
        let source = try SourceLoader.parse(Data("""
        {"name": "S", "apps": [{"name": "Örnek", "bundleIdentifier": "com.example.app", "versions": [
          {"version": "2", "downloadURL": "\(Self.link)"}]}]}
        """.utf8), sourceURL: Self.address)
        model.sources.show(sources: [source], updates: [:])
        model.sources.note(.ios, for: Self.link, of: Self.app)
        model.findUpdates()
        return source
    }

    @Test(arguments: [true, false]) func updatesEachAsItself(hasOrigins: Bool) async throws {
        var first = Sample.record("com.example.app.TEAM", days: 2)
        first.installedVersion = "1"
        let model = try await makeModel([first, copyRecord()], origins: hasOrigins ? nil : [
            AppOrigin(installedBundleIdentifier: first.bundleIdentifier, bundleIdentifier: Self.app, sourceURL: Self.address)])
        let source = try showSource(in: model)
        let (app, copy) = (try #require(installed(first.bundleIdentifier, in: model)),
                           try #require(installed("com.example.app.copy2.TEAM", in: model)))
        #expect(Set(model.sources.updates.keys) == [app.id, copy.id])
        // The page of the app is about the first one, in either order.
        model.state?.origins?.reverse()
        #expect(model.installed(.init(app: source.apps[0], source: source))?.id == app.id)
        #expect(model.offersCopy(of: .init(app: source.apps[0], source: source)))

        model.offerUpdate(for: copy.id)
        #expect(model.incoming?.replaces == copy.id && model.incoming?.title == "Örnek 2")
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.provisionRequests.map(\.bundleIdentifier) == ["com.example.app.copy2.TEAM"])
        #expect(installed("com.example.app.copy2.TEAM", in: model)?.version == "2")
        #expect(installed("com.example.app.copy2.TEAM", in: model)?.name == "Örnek 2")
        #expect(installed(first.bundleIdentifier, in: model)?.version == "1")
        model.findUpdates()
        #expect(Set(model.sources.updates.keys) == [app.id])
    }

    @Test func aFileCanUpdateACopy() async throws {
        let model = try await makeModel([Sample.record("com.example.app.TEAM", days: 2), copyRecord()])
        let copy = try #require(installed("com.example.app.copy2.TEAM", in: model))
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming.map(model.copies)?.map(\.id) == [copy.id])
        model.choose(.copy(copy.id))
        #expect(model.incoming?.replaces == copy.id && model.incoming?.title == "Örnek 2")
        model.choose(.first)
        #expect(model.incoming?.replaces == installed("com.example.app.TEAM", in: model)?.id && model.incoming?.title == "Örnek")
        model.choose(.copy(copy.id))
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.provisionRequests.map(\.bundleIdentifier) == ["com.example.app.copy2.TEAM"])
    }

    @Test func withoutTheFirstOneAFileInstallsThat() async throws {
        let model = try await makeModel([copyRecord()])
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming?.replaces == nil && model.incoming.map(model.place) == .first)
        await model.installIncoming()
        #expect(backend.provisionRequests.map(\.bundleIdentifier) == ["com.example.app.TEAM"] && model.apps.count == 3)
    }

    @Test func removingACopyLeavesTheFirst() async throws {
        let model = try await makeModel([Sample.record("com.example.app.TEAM", days: 2), copyRecord()])
        await model.uninstall(try #require(installed("com.example.app.copy2.TEAM", in: model)?.id))
        #expect(model.installProblem == nil && backend.removedApps == ["com.example.app.copy2.TEAM"])
        #expect(installed("com.example.app.TEAM", in: model) != nil && model.state?.origins?.count == 1)
    }

    // MARK: With a certificate

    private func makeModel(certificate appID: String, account: PhoneTransfer.Account? = nil) async throws -> PhoneModel {
        let id = appID == "*" ? Self.app : appID
        let model = try await makeModel([CertificateSample.record(id, appID: appID, days: 100)], account: account)
        try await model.addCertificate(p12: CertificateSample.p12, password: CertificateSample.password, profile: CertificateSample.profile(appID))
        return model
    }

    @Test func aWildcardSignsACopyAndUpdatesIt() async throws {
        let model = try await makeModel(certificate: "*")
        await model.open(file: try SampleArchive.ipa())
        model.choose(.newCopy)
        #expect(model.incoming?.conflict == nil && model.incoming?.replaces == nil)
        // The device lists the id it was signed for, the profile is the wildcard's.
        func expectInstall(_ identifier: String) {
            backend.installsWithoutApple = AppProvision(
                p12URL: store.root, p12Password: "", profileURL: store.root, bundleIdentifier: "com.example.app.copy2",
                applicationIdentifier: identifier, certificateSerial: "AB12", certificateSerials: ["AB12"], expiresAt: Sample.days(200))
        }
        backend.profileList = [InstalledProfile(applicationIdentifier: "TEAM.*", expiresAt: Sample.days(200), certificateSerials: ["AB12"])]
        expectInstall("TEAM.com.example.app.copy2")
        await model.installIncoming()
        #expect(model.installProblem == nil)
        let copy = try #require(installed("com.example.app.copy2", in: model))
        #expect(copy.applicationIdentifier == "TEAM.*" && copy.record.applicationIdentifier == "TEAM.*")
        #expect(copy.certificate?.id == model.certificates[0].id && copy.expiresAt == Sample.days(200))

        await model.open(file: try SampleArchive.ipa())
        model.choose(.copy(copy.id))
        #expect(model.incoming?.conflict == nil && model.incoming?.replaces == copy.id)
        await model.installIncoming()
        #expect(model.installProblem == nil && model.apps.count == 3)
    }

    @Test func aProfileForOneAppSignsNoCopy() async throws {
        let model = try await makeModel(certificate: Self.app)
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming?.replaces != nil && model.incoming.map(model.offersCopy) == false)
    }

    @Test func thenTheAppleIDSignsIt() async throws {
        let model = try await makeModel(certificate: Self.app, account: Sample.account)
        await model.open(file: try SampleArchive.ipa())
        let certificate = SigningChoice.certificate(model.certificates[0].id)
        #expect(model.incoming?.signer == certificate && model.incoming.map(model.offersCopy) == true)
        model.choose(.newCopy)
        #expect(model.incoming?.signer == .appleID && model.incoming?.conflict == nil)
        model.choose(certificate)
        #expect(model.incoming?.installsCopy == true && model.incoming?.conflict?.kind == .certificate(.notForCopy))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .certificate(.notForCopy) && model.apps.count == 2)
        model.choose(.first)
        #expect(model.incoming?.signer == certificate && model.incoming?.replaces != nil)
    }

    // MARK: Signing

    /// Signs a real app with the library the app uses.
    private func entitlements(_ id: String, profile appID: String) throws -> [[String: Any]] {
        let binary = try Data(contentsOf: #require(Bundle.main.executableURL))
        let widget = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "com.example.app.w", "CFBundleExecutable": "E", "CFBundlePackageType": "XPC!",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]], format: .xml, options: 0)
        let ipa = try SampleArchive.ipa(Self.app, binary: binary, extra: [
            .init(name: "Payload/App.app/PlugIns/W.appex/Info.plist", data: widget),
            .init(name: "Payload/App.app/PlugIns/W.appex/E", data: binary, isDeflated: true),
        ])
        let folder = ipa.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (p12, profile, output) = (folder.appending(path: "a.p12"), folder.appending(path: "a.mobileprovision"), folder.appending(path: "signed.ipa"))
        try CertificateSample.p12.write(to: p12)
        try CertificateSample.profile(appID, entitlements: [
            "keychain-access-groups": ["TEAM.*", "com.apple.token"], "com.apple.security.application-groups": ["group.\(appID)"],
        ]).write(to: profile)
        let provision = AppProvision(p12URL: p12, p12Password: CertificateSample.password, profileURL: profile, bundleIdentifier: id,
                                     applicationIdentifier: "TEAM.\(appID)", certificateSerial: "AB12", certificateSerials: ["AB12"])
        try PhoneSigner.sign(ipa, to: output, with: provision, options: .none)
        let zip = try ZipFile(url: output)
        return try ["App", "PlugIns/W.appex/E"].map { name in
            var reader = EntitlementReader()
            try zip.stream(#require(zip.entries.first { $0.name == "Payload/App.app/\(name)" })) { reader.take($0) }
            return reader.entitlements
        }
    }

    @Test func aCopyHasAKeychainOfItsOwn() throws {
        let id = "com.example.app.copy2.TEAM"
        for found in try entitlements(id, profile: id) {
            #expect(found["keychain-access-groups"] as? [String] == ["TEAM.\(id)", "com.apple.token"])
            #expect(found["application-identifier"] as? String == "TEAM.\(id)")
            #expect(found["com.apple.security.application-groups"] as? [String] == ["group.\(id)"])
        }
        for found in try entitlements("com.example.app.copy2", profile: "*") {
            #expect(found["keychain-access-groups"] as? [String] == ["TEAM.com.example.app.copy2", "com.apple.token"])
            #expect(found["application-identifier"] as? String == "TEAM.com.example.app.copy2")
            #expect(found["com.apple.security.application-groups"] == nil && found["get-task-allow"] as? Bool == false)
        }
    }

    /// Other groups would lose the logins of an app that is installed.
    @Test func otherAppsKeepWhatTheirProfileSays() throws {
        for found in try entitlements(Self.app, profile: "*") {
            #expect(found["keychain-access-groups"] as? [String] == ["TEAM.*", "com.apple.token"])
            #expect(found["application-identifier"] as? String == "TEAM.*")
            #expect(found["com.apple.security.application-groups"] as? [String] == ["group.*"])
        }
    }
}
