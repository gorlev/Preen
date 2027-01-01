// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Made-up profiles. The certificates are self-signed and their keys are gone.
private enum SampleProfile {
    /// Serial AB12.
    static let certificate = Data(base64Encoded: "MIICBTCCAaoCAwCrEjAKBggqhkjOPQQDAjASMRAwDgYDVQQDDAdFeGFtcGxlMCAXDTI3MDEwMTE2MTg1NVoYDzIxMjYxMjA4MTYxODU1WjASMRAwDgYDVQQDDAdFeGFtcGxlMIIBSzCCAQMGByqGSM49AgEwgfcCAQEwLAYHKoZIzj0BAQIhAP////8AAAABAAAAAAAAAAAAAAAA////////////////MFsEIP////8AAAABAAAAAAAAAAAAAAAA///////////////8BCBaxjXYqjqT57PrvVV2mIa8ZR0GsMxTsPY7zjw+J9JgSwMVAMSdNgiG5wSTamZ44ROdJreBn36QBEEEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li/hp/m47n60p8D54WK84zV2sxXs7LtkBoN79R9QIhAP////8AAAAA//////////+85vqtpxeehPO5ysL8YyVRAgEBA0IABFgLO2usiZlyphY7As2nrixluAoOGhH+KW3e35EDgFFpPvHjVqp2LsoBZJS43LILCa7YQNRAM8jGZhY3vTsnWrswCgYIKoZIzj0EAwIDSQAwRgIhAL5azoMy+EFkW9pP71Z3bL+SOvfG1akRBrLFX9jlItdJAiEAqzlWpA+MJkKgX8pAL/NQ0rTs7aetNw00cpmjz+v2bCk=")!
    /// Serial CD34.
    static let other = Data(base64Encoded: "MIICAzCCAaoCAwDNNDAKBggqhkjOPQQDAjASMRAwDgYDVQQDDAdFeGFtcGxlMCAXDTI3MDEwMTE2MTg1NVoYDzIxMjYxMjA4MTYxODU1WjASMRAwDgYDVQQDDAdFeGFtcGxlMIIBSzCCAQMGByqGSM49AgEwgfcCAQEwLAYHKoZIzj0BAQIhAP////8AAAABAAAAAAAAAAAAAAAA////////////////MFsEIP////8AAAABAAAAAAAAAAAAAAAA///////////////8BCBaxjXYqjqT57PrvVV2mIa8ZR0GsMxTsPY7zjw+J9JgSwMVAMSdNgiG5wSTamZ44ROdJreBn36QBEEEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li/hp/m47n60p8D54WK84zV2sxXs7LtkBoN79R9QIhAP////8AAAAA//////////+85vqtpxeehPO5ysL8YyVRAgEBA0IABADbXJQZhzwBu3EC+5qxvCvbjcaYy3wBO7btc3xLCAVLg2lcsJdiGoKRlMqJBo5ov89Vg3dEc8m9IQMhDge52/MwCgYIKoZIzj0EAwIDRwAwRAIgTH2Db/tbZ0KBU7T5p6x39UO0kvwp++Bk7jkzoH1OeG0CIHJIYzy7a6lv/Tmdu7gcJTPBGXobZpJOIvXbGQEjeIQd")!

    static func file(_ appID: String, days: Double = 100, team: String = Fixtures.teamID, devices: [String]? = [Fixtures.udid],
                     platform: String = "iOS", certificate: Data = certificate) throws -> Data {
        var plist: [String: Any] = [
            "Name": "Sample \(appID)", "TeamIdentifier": [team], "Platform": [platform],
            "ExpirationDate": Date(timeIntervalSinceNow: days * 86_400), "DeveloperCertificates": [certificate],
            "Entitlements": ["application-identifier": "\(team).\(appID)"],
        ]
        if let devices { plist["ProvisionedDevices"] = devices } else { plist["ProvisionsAllDevices"] = true }
        return message(try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
    }

    /// A CMS message without a signature, which is enough to be read.
    private static func message(_ content: Data) -> Data {
        func der(_ tag: UInt8, _ parts: Data...) -> Data {
            let body = parts.reduce(Data(), +)
            let size = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
            return Data([tag, 0x84]) + size + body
        }
        let oid = { (last: UInt8) in Data([0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, last]) }
        let inner = der(0x30, oid(1), der(0xa0, der(0x04, content)))
        return der(0x30, oid(2), der(0xa0, der(0x30, Data([0x02, 0x01, 0x01]), der(0x31), inner, der(0x31))))
    }
}

/// Profiles for extensions next to the one of a certificate.
@MainActor
struct ExtraProfileTests {
    private let team = Fixtures.teamID
    private let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private func extra(_ appID: String, days: Double = 100, devices: [String]? = nil, from date: Date? = nil) -> ExtraProfile {
        ExtraProfile(name: appID, applicationIdentifier: "\(team).\(appID)",
                     expiresAt: (date ?? now).addingTimeInterval(days * 86_400), devices: devices)
    }

    private func copy(of certificate: SigningCertificate, serial: String?) -> SigningCertificate {
        SigningCertificate(name: certificate.name, teamName: certificate.teamName, teamIdentifier: certificate.teamIdentifier,
                           expirationDate: certificate.expirationDate, platforms: certificate.platforms,
                           provisionFileName: certificate.provisionFileName, serialNumber: serial)
    }

    /// A model that keeps its files in a folder of its own.
    private func makeModel(main: String = "com.a", serial: String? = "AB12") -> (AppModel, SigningCertificate) {
        var certificate = Fixtures.certificate(id: UUID())
        (certificate.serialNumber, certificate.provisionFileName) = (serial, "main.mobileprovision")
        certificate.expirationDate = Date(timeIntervalSinceNow: 300 * 86_400)
        let model = AppModel(certificates: [certificate])
        model.certStore.folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PreenTests-\(UUID().uuidString)", isDirectory: true)
        model.profileIdentifiers["main.mobileprovision"] = "\(team).\(main)"
        return (model, certificate)
    }

    private func files(in model: AppModel) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: model.certStore.folder.path)) ?? [])
    }

    private func refuses(_ error: CertificateImportError, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("accepted instead of \(error)")
        } catch let found as CertificateImportError {
            #expect(found == error)
        } catch { Issue.record("\(error)") }
    }

    // MARK: Choosing

    @Test("An exact App ID comes first, then the longest wildcard, the certificate's own among them")
    func choosesTheClosest() {
        let (exact, near, wide) = (extra("com.a.widget"), extra("com.a.*"), extra("*"))
        func choice(_ main: String?, _ extras: [ExtraProfile], for id: String = "com.a.widget") -> ExtraProfile.Choice? {
            ExtraProfile.choice(for: id, main: main.map { "\(team).\($0)" }, extras: extras, device: nil, at: now)
        }
        #expect(choice("com.a", [wide, near, exact]) == .extra(exact))
        #expect(choice("com.a", [wide, near]) == .extra(near))
        #expect(choice("com.a", [wide]) == .extra(wide))
        #expect(choice("*", [near]) == .extra(near))
        #expect(choice("com.a.*", [wide]) == .main)
        #expect(choice("com.a.widget", [near]) == .main)
        #expect(choice("com.a", []) == nil)
        #expect(choice("com.a", [exact], for: "com.a.widget.more") == nil)
        #expect(choice("com.a", [exact], for: "com.a.Widget") == nil)
        #expect(choice("com.a", [near], for: "com.ab") == nil)
        #expect(choice("com.a", [near], for: "com.a.") == nil)
        #expect(choice(nil, [near]) == .extra(near))
    }

    @Test("Expired profiles and ones without the device are passed over")
    func passesOverUnusable() {
        let wide = extra("*")
        func chosen(_ profile: ExtraProfile, device: String? = Fixtures.udid) -> ExtraProfile? {
            ExtraProfile.chosen(for: ["com.a.widget"], main: "\(team).com.a", extras: [wide, profile], device: device, at: now)["com.a.widget"]
        }
        #expect(chosen(extra("com.a.widget", days: 0)) == wide)
        #expect(chosen(extra("com.a.widget", devices: ["OTHER"])) == wide)
        #expect(chosen(extra("com.a.widget", devices: [])) == wide)
        let listed = extra("com.a.widget", devices: [Fixtures.udid.lowercased().replacingOccurrences(of: "-", with: "")])
        #expect(chosen(listed) == listed)
        // Saved to a file, for whichever device.
        let other = extra("com.a.widget", devices: ["OTHER"])
        #expect(chosen(other, device: nil) == other)
    }

    @Test("Only extensions with a profile of their own are named")
    func leavesTheRestToTheApp() {
        let widget = extra("com.a.widget")
        let chosen = ExtraProfile.chosen(for: ["com.a.widget", "com.a.share"], main: "\(team).com.a", extras: [widget], device: nil, at: now)
        #expect(chosen == ["com.a.widget": widget])
        #expect(ExtraProfile.chosen(for: ["com.a.widget"], main: "\(team).*", extras: [], device: nil, at: now).isEmpty)
    }

    /// An .ipa whose extensions have these ids.
    private func makeIPA(app: String, extensions: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PreenTests-\(UUID().uuidString)", isDirectory: true)
        let bundle = root.appendingPathComponent("Payload/A.app")
        func write(_ id: String, in folder: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
                .write(to: folder.appendingPathComponent("Info.plist"))
        }
        try write(app, in: bundle)
        for (index, id) in extensions.enumerated() { try write(id, in: bundle.appendingPathComponent("PlugIns/E\(index).appex")) }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        (zip.arguments, zip.currentDirectoryURL) = (["-qr", "a.ipa", "Payload"], root)
        try zip.run()
        zip.waitUntilExit()
        return root.appendingPathComponent("a.ipa")
    }

    @Test("Extensions are looked up by the id they are signed with")
    func extensionsMoveWithTheApp() async throws {
        let ipa = try makeIPA(app: "org.old", extensions: ["org.old.widget", "org.older.share"])
        defer { try? FileManager.default.removeItem(at: ipa.deletingLastPathComponent()) }
        #expect(Set(AppCapabilities.extensionIdentifiers(in: ipa, signedAs: nil)) == ["org.old.widget", "org.older.share"])
        #expect(Set(AppCapabilities.extensionIdentifiers(in: ipa, signedAs: "")) == ["org.old.widget", "org.older.share"])
        #expect(Set(AppCapabilities.extensionIdentifiers(in: ipa, signedAs: "com.a")) == ["com.a.widget", "org.older.share"])

        let (model, certificate) = makeModel()
        try await model.addExtraProfile(SampleProfile.file("com.a.widget"), to: certificate.id)
        var options = SigningOptions()
        func found() async -> [String] {
            await model.extraProfiles(of: model.certificates[0], for: ipa, options: options, on: Fixtures.device()).keys.sorted()
        }
        #expect(await found() == [])
        options.bundleIdentifier = " com.a "
        #expect(await found() == ["com.a.widget"])
        options.removeExtensions = true
        #expect(await found() == [])
        // A file that is gone is not asked for.
        options.removeExtensions = false
        try FileManager.default.removeItem(at: model.certStore.folder)
        #expect(await found() == [])
    }

    // MARK: Adding and removing

    @Test("A profile that does not belong to the certificate is refused, with the reason")
    func refusesWhatDoesNotFit() async {
        let (model, certificate) = makeModel()
        func add(_ data: Data) async throws { try await model.addExtraProfile(data, to: certificate.id) }
        await refuses(.invalidProfile) { try await add(Data("no".utf8)) }
        await refuses(.profileExpired) { try await add(SampleProfile.file("com.a.widget", days: -1)) }
        await refuses(.profileMismatch) { try await add(SampleProfile.file("com.a.widget", certificate: SampleProfile.other)) }
        await refuses(.profileOfOtherTeam) { try await add(SampleProfile.file("com.a.widget", team: "ZZZZZZZZZZ")) }
        await refuses(.profileForOtherPlatform) { try await add(SampleProfile.file("com.a.widget", platform: "tvOS")) }
        await refuses(.mainProfileAppID) { try await add(SampleProfile.file("com.a")) }
        #expect(model.certificates[0].extraProfiles == nil && files(in: model).isEmpty)
    }

    @Test("A later profile for the same App ID takes the old one's place")
    func replaces() async throws {
        let (model, certificate) = makeModel()
        try await model.addExtraProfile(SampleProfile.file("com.a.widget", days: 50), to: certificate.id)
        try await model.addExtraProfile(SampleProfile.file("com.a.share", devices: nil), to: certificate.id)
        let old = try #require(model.certificates[0].extraProfiles?.first)
        #expect(old.devices == [Fixtures.udid] && model.certificates[0].extraProfiles?.last?.devices == nil)
        try await model.addExtraProfile(SampleProfile.file("com.a.widget", days: 90), to: certificate.id)
        let extras = try #require(model.certificates[0].extraProfiles)
        #expect(extras.map(\.appID) == ["com.a.share", "com.a.widget"] && !extras.contains(old))
        #expect(files(in: model) == Set(extras.map(\.fileName) + ["certificates.json"]))
        await refuses(.profileOlder) { try await model.addExtraProfile(SampleProfile.file("com.a.widget", days: 60), to: certificate.id) }
        #expect(model.certStore.load() == model.certificates)
    }

    @Test("Adding several files reports the bad ones and keeps the good ones")
    func addsSeveral() async throws {
        let (model, certificate) = makeModel()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PreenTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (good, bad) = (folder.appendingPathComponent("good.mobileprovision"), folder.appendingPathComponent("bad.mobileprovision"))
        try SampleProfile.file("com.a.widget").write(to: good)
        try Data("no".utf8).write(to: bad)
        let problems = await model.addExtraProfiles(from: [bad, good], to: certificate.id)
        #expect(problems.count == 1 && problems[0].hasPrefix("bad.mobileprovision"))
        #expect(model.certificates[0].extraProfiles?.map(\.appID) == ["com.a.widget"])
    }

    @Test("Files go with their profile, and with the certificate")
    func deletesFiles() async throws {
        let (model, certificate) = makeModel()
        for id in ["com.a.widget", "com.a.share"] { try await model.addExtraProfile(SampleProfile.file(id), to: certificate.id) }
        try Data().write(to: model.certStore.fileURL("main.mobileprovision"))
        let first = try #require(model.certificates[0].extraProfiles?.first)
        model.removeExtraProfile(first, from: certificate.id)
        #expect(model.certificates[0].extraProfiles?.map(\.appID) == ["com.a.share"])
        #expect(!files(in: model).contains(first.fileName) && files(in: model).count == 3)
        model.certStore.deleteFiles(of: model.certificates[0])
        #expect(files(in: model) == ["certificates.json"])
    }

    @Test("A certificate imported again takes its extra profiles along")
    func keepsThemAcrossImports() async throws {
        let (model, certificate) = makeModel()
        try await model.addExtraProfile(SampleProfile.file("com.a.widget"), to: certificate.id)
        let (again, other) = (copy(of: certificate, serial: "AB12"), copy(of: certificate, serial: "CD34"))
        model.certificates += [again, other]
        await model.takeExtraProfiles(to: again)
        await model.takeExtraProfiles(to: other)
        #expect(model.certificates.map { $0.extraProfiles?.count } == [1, 1, nil])
        // Files of their own, so that either can be removed.
        #expect(model.certificates[0].extraProfiles != model.certificates[1].extraProfiles)
    }

    // MARK: Renewing

    /// A record of an app whose widget has a profile for `days`.
    private func record(_ certificate: SigningCertificate, days: Double) -> InstallRecord {
        var record = Fixtures.installRecord(Fixtures.libraryApp("A", bundleID: "com.a"), udid: Fixtures.udid, certificateID: certificate.id)
        record.applicationIdentifier = "\(team).com.a"
        record.extensionIdentifiers = ["com.a.widget": "\(team).com.a.widget"]
        record.expiresAt = Date(timeIntervalSinceNow: days * 86_400)
        return record
    }

    @Test("An extension's profile that ends first decides when a renewal helps")
    func renewsWithALaterExtensionProfile() async throws {
        let (model, certificate) = makeModel()
        try await model.addExtraProfile(SampleProfile.file("com.a.widget", days: 1), to: certificate.id)
        let record = record(certificate, days: 1)
        // The certificate lasts longer, but signing again would change nothing.
        #expect(model.refreshCertificate(for: record, manual: false) == nil)
        #expect(model.refreshCertificate(for: record, manual: true)?.id == certificate.id)
        try await model.addExtraProfile(SampleProfile.file("com.a.widget", days: 50), to: certificate.id)
        #expect(model.refreshCertificate(for: record, manual: false)?.id == certificate.id)
        let expiry = try #require(model.expiry(of: model.certificates[0], renewing: record))
        #expect(abs(expiry.timeIntervalSinceNow - 50 * 86_400) < 60)
    }

    @Test("A renewal nobody asked for does not take an extension its profile")
    func waitsForTheExtensionProfile() async throws {
        let (model, certificate) = makeModel()
        let record = record(certificate, days: 1)
        #expect(model.refreshCertificate(for: record, manual: false) == nil)
        #expect(model.refreshCertificate(for: record, manual: true) != nil)
        // Another certificate keeps the app open, if nothing better is there.
        let other = copy(of: certificate, serial: "AB12")
        model.certificates.append(other)
        #expect(model.refreshCertificate(for: record, manual: false)?.id == other.id)
        try await model.addExtraProfile(SampleProfile.file("com.a.widget", days: 50), to: certificate.id)
        #expect(model.refreshCertificate(for: record, manual: false)?.id == certificate.id)
    }

    @Test("The phone's record of its extensions is taken over")
    func adoptsExtensions() {
        let mine = Fixtures.installRecord(Fixtures.libraryApp("A", bundleID: "com.a"), udid: Fixtures.udid)
        var install = mine
        install.extensionIdentifiers = ["com.a.widget": "T.com.a.widget"]
        #expect(mine.adopting(install).extensionIdentifiers == install.extensionIdentifiers)
        #expect(install.adopting(mine).extensionIdentifiers == nil)
    }

    // MARK: Files of other versions

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    @Test("Without extra profiles everything is written as before")
    func writesNothingNew() throws {
        let manifest = Fixtures.manifest()
        #expect(try object(manifest.certificates[0].certificate)["extraProfiles"] == nil)
        #expect(try object(manifest.certificates[0])["extraProfileEntries"] == nil)
        #expect(try object(manifest.installRecords[0])["extensionIdentifiers"] == nil)
        #expect(try object(PhoneTransfer.Certificates.Item(p12: Data(), password: "", profile: Data()))["extraProfiles"] == nil)
    }

    @Test("Files written by 0.6 are read")
    func readsOldFiles() throws {
        let certificates = #"[{"id":"11111111-1111-1111-1111-111111111111","name":"Old","teamName":"T","teamIdentifier":"A1B2C3D4E5","expirationDate":820000000,"platform":"development","hasProvisioningProfile":true,"platforms":["iOS"],"p12FileName":"a.p12","provisionFileName":"a.mobileprovision","serialNumber":"AB12"}]"#
        let old = try JSONDecoder().decode([SigningCertificate].self, from: Data(certificates.utf8))
        #expect(old[0].provisionFileName == "a.mobileprovision" && old[0].extraProfiles == nil)
        let backup = #"{"certificate":\#(certificates.dropFirst().dropLast()),"p12Password":"p","p12Entry":"certificates/a.p12","contentHash":"00"}"#
        #expect(try JSONDecoder().decode(BackupCertificate.self, from: Data(backup.utf8)).extraProfileEntries == nil)
        let item = #"{"p12":"AA==","password":"p","profile":"AA=="}"#
        #expect(try PhoneTransferCoding.decode(PhoneTransfer.Certificates.Item.self, from: Data(item.utf8)).extraProfiles == nil)
    }

    @Test("A backup brings the extra profiles along")
    func backupRoundTrip() async throws {
        let (model, certificate) = makeModel()
        for id in ["com.a.widget", "com.a.share"] { try await model.addExtraProfile(SampleProfile.file(id, days: 50), to: certificate.id) }
        let files = model.certStore.extraProfileFiles(of: model.certificates[0])
        var manifest = Fixtures.manifest()
        manifest.certificates[0].certificate = model.certificates[0]
        manifest.certificates[0].extraProfileEntries = files.map { "certificates/\($0.lastPathComponent)" }
        let items = try [BackupArchive.Item(name: BackupManifest.entryName, data: manifest.encoded())]
            + files.map { .init(name: "certificates/\($0.lastPathComponent)", data: try Data(contentsOf: $0)) }
        let archive = try BackupArchive.encrypt(items, password: "parola", iterations: 10_000)

        let read = try BackupArchive.decrypt(archive, password: "parola")
        let entries = try #require(BackupManifest.decode(read[0].data).certificates[0].extraProfileEntries)
        let restored = entries.compactMap { entry in read.first { $0.name == entry }?.data }
        #expect(restored.count == 2)
        // The other Mac has a later one already.
        let (new, target) = makeModel()
        try await new.addExtraProfile(SampleProfile.file("com.a.share", days: 80), to: target.id)
        let later = new.certificates[0].extraProfiles
        #expect(await new.restoreExtraProfiles(restored, to: target.id).isEmpty)
        #expect(new.certificates[0].extraProfiles?.map(\.appID) == ["com.a.share", "com.a.widget"])
        #expect(new.certificates[0].extraProfiles?.first == later?.first)
        let expired = try SampleProfile.file("com.a.old", days: -1)
        #expect(await new.restoreExtraProfiles([expired], to: target.id).count == 1)
    }

    @Test("A phone gets the profiles it can use, and hears of new ones only when asked again")
    func transfer() async throws {
        let (model, certificate) = makeModel()
        model.phoneSync[Fixtures.udid] = .init(sentCertificates: [certificate.id])
        try await model.addExtraProfile(SampleProfile.file("com.a.widget"), to: certificate.id)
        #expect(model.phoneSync[Fixtures.udid]?.sentCertificates == [])
        try await model.addExtraProfile(SampleProfile.file("com.a.share", devices: ["OTHER"]), to: certificate.id)
        let sent = try model.certStore.extraProfileFiles(of: model.certificates[0]) { $0.isUsable(on: Fixtures.udid, at: Date()) }
            .map { try Data(contentsOf: $0) }
        #expect(sent.count == 1)
        let item = PhoneTransfer.Certificates.Item(p12: Data(), password: "", profile: Data(), extraProfiles: sent)
        let copy = try PhoneTransferCoding.decode(PhoneTransfer.Certificates.Item.self, from: PhoneTransferCoding.encode(item))
        #expect(copy.extraProfiles == sent)
    }
}
