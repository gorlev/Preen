// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Preen

@MainActor
@Suite("Preen on the iPhone")
struct PhoneClientTests {
    let phone = Fixtures.device()
    let account = PhoneTransfer.Account(email: "user@example.com", teamID: Fixtures.teamID,
                                        teams: [AppleTeam(id: Fixtures.teamID, name: "Free", isFree: true)],
                                        hasSession: false)

    private func record(_ bundleID: String = "com.example.alpha", udid: String = Fixtures.udid) -> InstallRecord {
        Fixtures.installRecord(Fixtures.libraryApp("Alpha", bundleID: bundleID), udid: udid, mode: .appleID)
    }

    private func renewal(of record: InstallRecord, days: Double, id: UUID? = nil) -> PhoneState.Renewal {
        PhoneState.Renewal(recordID: id ?? record.id, bundleIdentifier: record.bundleIdentifier,
                           renewedAt: record.installedAt.addingTimeInterval(days * 86_400),
                           expiresAt: record.expiresAt!.addingTimeInterval(days * 86_400))
    }

    // MARK: Certificates

    @Test("Certificates go along until the phone confirms this request")
    func certificateRequests() throws {
        var status = PhoneClient.SyncStatus()
        let wanted = UUID()
        status.certificates = .init(certificates: [wanted])
        #expect(status.hasUnsentCertificates)
        status.mark = PhoneClient.SyncMark(records: [], on: Fixtures.udid, account: nil, isSignedIn: false)
        status.mark?.certificateRequest = status.certificates?.id
        #expect(!status.hasUnsentCertificates && status.certificates != nil)

        let id = status.certificates?.id
        let answers = [nil, UUID(), id].map { status.confirmCertificates(PhoneState(renewals: [], certificateRequest: $0)) }
        #expect(answers == [false, false, true])
        #expect(status.certificates == nil && status.sentCertificates == [wanted] && !status.hasUnsentCertificates)
    }

    @Test("Only certificates whose profile works on that phone are offered")
    func usableCertificates() {
        func profile(_ devices: [String], platform: String = "iOS", days: Double = 30, id: String = "TEAM.*") -> ProvisionInfo {
            ProvisionInfo(plist: ["Entitlements": ["application-identifier": id], "Platform": [platform],
                                  "ProvisionedDevices": devices, "ExpirationDate": Date().addingTimeInterval(days * 86_400)])
        }
        #expect(PhoneClient.canUse(profile([Fixtures.udid]), on: Fixtures.udid))
        #expect(!PhoneClient.canUse(profile(["OTHER"]), on: Fixtures.udid))
        #expect(!PhoneClient.canUse(profile([Fixtures.udid], platform: "tvOS"), on: Fixtures.udid))
        #expect(!PhoneClient.canUse(profile([Fixtures.udid], days: -1), on: Fixtures.udid))
    }

    @Test("A source without an icon shows that of its first app")
    func sourceArtwork() {
        let icon = URL(string: "https://example.com/icon.png")!
        var source = Fixtures.source("Example", apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")])
        #expect(source.artworkURL == nil)
        source.apps[0].iconURL = icon
        #expect(source.artworkURL == icon)
        source.iconURL = URL(string: "https://example.com/own.png")
        #expect(source.artworkURL == source.iconURL)
    }

    // MARK: Which phones

    @Test("Only iPhones with iOS 17.4 or later")
    func support() {
        func device(_ kind: Device.Kind, _ version: String) -> Device {
            Device(name: "Sample", kind: kind, osVersion: version, udid: Fixtures.udid, connection: .usb)
        }
        #expect(PhoneClient.supports(device(.iphone, "17.4")))
        #expect(PhoneClient.supports(device(.iphone, "26.1")))
        #expect(!PhoneClient.supports(device(.iphone, "17.3.1")))
        #expect(!PhoneClient.supports(device(.iphone, "")))
        #expect(PhoneClient.supports(device(.ipad, "26.1")))
        #expect(!PhoneClient.supports(device(.appletv, "26.1")))
    }

    @Test("Finds Preen on the phone under its own or the team's bundle id")
    func client() {
        let own = record("com.preen.mobile"), team = record("com.preen.mobile.\(Fixtures.teamID)")
        #expect(PhoneClient.client(on: Fixtures.udid, in: [record(), own])?.id == own.id)
        #expect(PhoneClient.client(on: Fixtures.udid, in: [record(), team])?.id == team.id)
        #expect(PhoneClient.client(on: "OTHER", in: [own, team]) == nil)
        #expect(PhoneClient.client(on: Fixtures.udid, in: [record("com.preen.mobile.other")]) == nil)
    }

    @Test("No room when a free account's three places are taken by other apps")
    func freePlaces() {
        func app(_ id: String) -> DeviceApp {
            DeviceApp(bundleIdentifier: id, name: id, version: "1", build: "1", isSideloaded: true,
                      teamID: Fixtures.teamID)
        }
        let model = AppModel(devices: [phone])
        model.appleTeams = account.teams
        let others = [app("com.example.a"), app("com.example.b")]
        model.deviceApps[phone.udid] = DeviceAppList(apps: others)
        #expect(!model.hasNoPlaceForPhoneClient(on: phone))
        model.deviceApps[phone.udid] = DeviceAppList(apps: others + [app("com.example.c")])
        #expect(model.hasNoPlaceForPhoneClient(on: phone))
        // Installing over the copy that is there needs no new place.
        model.deviceApps[phone.udid] = DeviceAppList(apps: others + [app("com.preen.mobile.\(Fixtures.teamID)")])
        #expect(!model.hasNoPlaceForPhoneClient(on: phone))
    }

    // MARK: Transfer

    @Test("Sends the installs of this phone only")
    func transferRecords() {
        let mine = record(), other = record(udid: "OTHER")
        let transfer = PhoneClient.transfer(for: phone, records: [mine, other], account: account)
        #expect(transfer.records.map(\.id) == [mine.id])
        #expect(transfer.deviceUDID == phone.udid && transfer.deviceName == phone.name)
        #expect(transfer.account == account)
    }

    @Test("The folder is private, has no password and is deleted after success and failure")
    func transferFolder() throws {
        struct Failure: Error {}
        let transfer = PhoneClient.transfer(for: phone, records: [record()], account: account)
        var folders: [URL] = []
        for fails in [false, true] {
            let send = {
                try PhoneClientService.withTransferFolder(for: transfer, exportSession: { folder in
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }, body: { folder in
                    folders.append(folder)
                    let file = folder.appendingPathComponent("transfer.json")
                    func mode(_ url: URL) throws -> Int? {
                        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
                    }
                    #expect(try mode(folder) == 0o700)
                    #expect(try mode(file) == 0o600)
                    let data = try Data(contentsOf: file)
                    #expect(!String(decoding: data, as: UTF8.self).lowercased().contains("password"))
                    let sent = try PhoneTransferCoding.decode(PhoneTransfer.self, from: data)
                    #expect(sent.account?.hasSession == true)
                    #expect(sent.records.count == 1)
                    if fails { throw Failure() }
                })
            }
            if fails { #expect(throws: Failure.self) { try send() } } else { try send() }
        }
        #expect(folders.count == 2)
        #expect(folders.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test("Without a session the transfer says so and leaves nothing half written")
    func transferWithoutSession() throws {
        let transfer = PhoneClient.transfer(for: phone, records: [], account: account)
        try PhoneClientService.withTransferFolder(for: transfer, exportSession: { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            throw CocoaError(.fileWriteUnknown)
        }, body: { folder in
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(names == ["transfer.json"])
            let data = try Data(contentsOf: folder.appendingPathComponent("transfer.json"))
            #expect(try PhoneTransferCoding.decode(PhoneTransfer.self, from: data).account?.hasSession == false)
        })
    }

    @Test("A missing pairing record is told apart from other failures")
    func errors() {
        #expect(PhoneClientError(backend: "no pairing record for this device") == .noPairingRecord)
        #expect(PhoneClientError(backend: "timed out") == .transferFailed("timed out"))
    }

    @Test("Only a missing pairing record asks for the cable before the install")
    func needsCable() {
        #expect(PhoneClientService.needsCable(response: #"{"error":"no pairing record: missing PairRecordData"}"#))
        #expect(!PhoneClientService.needsCable(response: #"{"error":"reading the pairing record timed out"}"#))
        #expect(!PhoneClientService.needsCable(response: #"{"ok":true}"#))
        #expect(!PhoneClientService.needsCable(response: nil))
    }

    // MARK: Renewals made on the phone

    @Test("A newer renewal moves the record forward")
    func mergeNewer() {
        var expired = record()
        expired.refreshProblem = "waiting"
        let other = record("com.example.beta")
        let newer = renewal(of: expired, days: 6)
        let merged = PhoneClient.merging(PhoneState(renewals: [renewal(of: expired, days: 3), newer]),
                                         into: [expired, other], on: Fixtures.udid)
        #expect(merged[0].expiresAt == newer.expiresAt)
        #expect(merged[0].installedAt == newer.renewedAt)
        #expect(merged[0].refreshProblem == nil)
        #expect(merged[1] == other)
    }

    @Test("Older and unknown renewals change nothing")
    func mergeIgnored() {
        let mine = record()
        var elsewhere = record()
        elsewhere.deviceUDID = "OTHER"
        var lasting = record("com.example.beta")
        lasting.expiresAt = nil
        let state = PhoneState(renewals: [
            renewal(of: mine, days: 0), renewal(of: mine, days: -2), renewal(of: mine, days: 5, id: UUID()),
            renewal(of: elsewhere, days: 5),
            .init(recordID: lasting.id, bundleIdentifier: lasting.bundleIdentifier,
                  renewedAt: .distantFuture, expiresAt: .distantFuture)
        ])
        let records = [mine, elsewhere, lasting]
        #expect(PhoneClient.merging(state, into: records, on: Fixtures.udid) == records)
    }

    // MARK: Installs and removals made on the phone

    private func install(of record: InstallRecord, version: String, days: Double = 1) -> InstallRecord {
        var copy = record
        copy.installedVersion = version
        copy.installedAt = record.installedAt.addingTimeInterval(days * 86_400)
        copy.expiresAt = record.expiresAt!.addingTimeInterval(days * 86_400)
        copy.certificateSerial = "CD34"
        return copy
    }

    @Test("A later install on the phone is taken over, with the Mac's own choices kept")
    func mergeInstall() {
        var mine = record()
        (mine.installedVersion, mine.keptIPAURL, mine.autoRefresh) = ("1.0", URL(fileURLWithPath: "/tmp/old.ipa"), false)
        mine.options.displayName = "Mine"
        mine.options.bundleVersion = "9"
        let update = install(of: mine, version: "2.0")
        let renewal = PhoneState.Renewal(recordID: mine.id, bundleIdentifier: mine.bundleIdentifier,
                                         renewedAt: update.installedAt.addingTimeInterval(60),
                                         expiresAt: update.expiresAt!.addingTimeInterval(60))
        let state = PhoneState(renewals: [renewal], installs: [update, install(of: record("com.example.unknown"), version: "1")])
        let merged = PhoneClient.merging(state, into: [mine], on: Fixtures.udid)
        #expect(merged.count == 1)
        #expect(merged[0].installedVersion == "2.0" && merged[0].certificateSerial == "CD34")
        #expect(merged[0].expiresAt == renewal.expiresAt)
        #expect(merged[0].id == mine.id && !merged[0].autoRefresh)
        #expect(merged[0].keptIPAURL == nil)
        #expect(merged[0].options.displayName == "Mine" && merged[0].options.bundleVersion.isEmpty)
        // Older than the Mac's own install.
        let old = PhoneState(renewals: [], installs: [install(of: mine, version: "0.9", days: -1)])
        #expect(PhoneClient.merging(old, into: [mine], on: Fixtures.udid) == [mine])
    }

    @Test("An app removed on the phone is forgotten, unless the Mac installed it since")
    func mergeRemoval() {
        let mine = record(), elsewhere = record(udid: "OTHER")
        let state = PhoneState(renewals: [], removed: [mine.bundleIdentifier])
        func merged(_ state: PhoneState, sentAt: Date?) -> [InstallRecord] {
            PhoneClient.merging(state, into: [mine, elsewhere], on: Fixtures.udid, sentAt: sentAt)
        }
        #expect(merged(state, sentAt: mine.installedAt.addingTimeInterval(1)) == [elsewhere])
        #expect(merged(state, sentAt: mine.installedAt.addingTimeInterval(-1)).count == 2)
        #expect(merged(state, sentAt: nil).count == 2)
        let again = PhoneState(renewals: [], installs: [install(of: mine, version: "2.0")], removed: [mine.bundleIdentifier])
        #expect(merged(again, sentAt: .distantFuture).count == 2)
    }

    @Test("Renewing never goes back to an older version than the phone has")
    func noDowngrade() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.ipa"), kept = folder.appendingPathComponent("kept.ipa")
        for url in [file, kept] { try Data("ipa".utf8).write(to: url) }
        var app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha", version: "1.0")
        app.localIPAURL = file
        var mine = Fixtures.installRecord(app, udid: Fixtures.udid, mode: .appleID)
        mine.installedVersion = "1.0"
        let model = AppModel(library: [app], devices: [phone])
        model.appleEmail = "user@example.com"
        model.installRecords = [mine]
        #expect(model.outdatedFileProblem(mine) == nil)

        model.adopt(PhoneState(renewals: [], installs: [install(of: mine, version: "2.0")]), from: Fixtures.udid)
        let updated = try #require(model.installRecords.first)
        #expect(updated.installedVersion == "2.0")
        for manual in [true, false] {
            #expect(model.refresh(updated, manual: manual)?.contains("2.0") == true)
        }
        #expect(model.jobs.isEmpty)
        #expect(model.installRecords.first?.refreshProblem != nil)

        // The Library's older file does not become the record's own either.
        let result = InstallHistory.replacing(with: Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha", version: "1.5"),
                                              in: [app], records: [updated])
        #expect(result.records[0].keptIPAURL == nil)

        // The same version written differently is no downgrade.
        var same = updated
        same.installedVersion = "1.0.0"
        #expect(model.outdatedFileProblem(same) == nil)
        // A certificate install is refused the same way.
        var certificate = updated
        certificate.mode = .certificate
        model.installRecords = [certificate]
        #expect(model.refresh(certificate, manual: true)?.contains("2.0") == true)
    }

    // MARK: Origins and sources

    @Test("Says where the apps came from")
    func origins() {
        var app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha", sourceName: "Two")
        app.skippedVersion = "3.0"
        var mine = Fixtures.installRecord(app, udid: Fixtures.udid, mode: .appleID)
        mine.bundleIdentifier += ".\(Fixtures.teamID)"
        let sources = ["One", "Two"].map {
            Fixtures.source($0, apps: [Fixtures.storeApp("Alpha", bundleID: "com.example.alpha")])
        }
        let origins = PhoneClient.origins(of: [mine, record("com.example.beta"), Fixtures.installRecord(app, udid: "OTHER")],
                                          on: Fixtures.udid, library: [app], sources: sources)
        #expect(origins == [AppOrigin(installedBundleIdentifier: mine.bundleIdentifier, bundleIdentifier: "com.example.alpha",
                                      sourceURL: sources[1].sourceURL, skippedVersion: "3.0")])
    }

    @Test("A changed source list or skipped version is sent, their order is not")
    func syncMarkSources() throws {
        let urls = ["https://a.example", "https://b.example"].map { URL(string: $0)! }
        var origin = AppOrigin(installedBundleIdentifier: "a", bundleIdentifier: "a")
        let mark = PhoneClient.SyncMark(records: [], on: Fixtures.udid, account: nil, isSignedIn: true,
                                        origins: [origin], sources: urls)
        func isCurrent(_ sources: [URL]) -> Bool {
            mark.isCurrent(records: [], on: Fixtures.udid, account: nil, isSignedIn: true, origins: [origin], sources: sources)
        }
        #expect(isCurrent(urls.reversed()))
        #expect(!isCurrent([urls[0]]))
        origin.skippedVersion = "2"
        #expect(!isCurrent(urls))
        // A mark stored by an earlier version still decodes, and is out of date.
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(mark)) as? [String: Any])
        json["sources"] = nil
        let old = try JSONDecoder().decode(PhoneClient.SyncMark.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!old.isCurrent(records: [], on: Fixtures.udid, account: nil, isSignedIn: true))
    }

    @Test("A transfer without the newer fields still decodes")
    func oldTransfer() throws {
        let json = #"{"version":1,"createdAt":"2026-12-28T10:00:00Z","deviceUDID":"A","deviceName":"B","records":[]}"#
        let transfer = try PhoneTransferCoding.decode(PhoneTransfer.self, from: Data(json.utf8))
        #expect(transfer.origins == nil && transfer.sources == nil && transfer.macID == nil)
        #expect(try PhoneTransferCoding.decode(PhoneState.self, from: Data(#"{"version":1,"renewals":[]}"#.utf8)).installs == nil)
    }

    // MARK: Choices about updates made on the phone

    private func choice(_ bundleID: String, skipped: String? = "2", ignores: Bool = false, at date: Double) -> UpdateChoice {
        UpdateChoice(installedBundleIdentifier: bundleID, skippedVersion: skipped, ignoresUpdates: ignores,
                     changedAt: Date(timeIntervalSinceReferenceDate: date))
    }

    @Test("A choice made on the phone reaches the Library app, unless one here is later")
    func phoneChoices() {
        var app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        let installed = Fixtures.installRecord(app, udid: Fixtures.udid, mode: .appleID)
        func apply(_ choices: [UpdateChoice], to app: LibraryApp, udid: String = Fixtures.udid) -> LibraryApp {
            PhoneClient.applying(choices, to: [app], records: [installed], on: udid)[0]
        }
        let id = installed.bundleIdentifier
        app = apply([choice(id, ignores: true, at: 200)], to: app)
        #expect(app.skippedVersion == "2" && app.ignoresUpdates == true)
        #expect(app.updateChoiceChangedAt == Date(timeIntervalSinceReferenceDate: 200))
        // Undone here later: the phone's older choice, read again, stays out.
        (app.skippedVersion, app.ignoresUpdates) = (nil, nil)
        app.updateChoiceChangedAt = Date(timeIntervalSinceReferenceDate: 300.5)
        #expect(apply([choice(id, at: 200)], to: app) == app)
        #expect(apply([choice(id, at: 300)], to: app) == app)
        #expect(apply([choice(id, skipped: "3", at: 400)], to: app).skippedVersion == "3")
        #expect(apply([choice(id, at: 400)], to: app, udid: "OTHER") == app)
        #expect(apply([choice("com.example.unknown", at: 400)], to: app) == app)
    }

    @Test("The next transfer has the phone's choice, also when no record changed")
    func adoptsChoices() {
        let app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        let installed = Fixtures.installRecord(app, udid: Fixtures.udid, mode: .appleID)
        let model = AppModel(devices: [phone])
        model.library = [app]
        model.installRecords = [installed]
        model.adopt(PhoneState(renewals: [], updateChoices: [choice(installed.bundleIdentifier, at: 200)]), from: Fixtures.udid)
        let origin = PhoneClient.origins(of: model.installRecords, on: Fixtures.udid, library: model.library, sources: []).first
        #expect(origin?.skippedVersion == "2" && origin?.choiceChangedAt == Date(timeIntervalSinceReferenceDate: 200))
        #expect(choice(installed.bundleIdentifier, at: 200).isSettled(by: origin))
    }

    @Test("The choices survive the file, and an earlier Preen's files have none")
    func choiceFiles() throws {
        let state = PhoneState(renewals: [], updateChoices: [choice("com.example.alpha", ignores: true, at: 200)])
        let read = try PhoneTransferCoding.decode(PhoneState.self, from: PhoneTransferCoding.encode(state))
        #expect(read.updateChoices == state.updateChoices)
        let old = Data(#"{"version":1,"renewals":[]}"#.utf8)
        #expect(try PhoneTransferCoding.decode(PhoneState.self, from: old).updateChoices == nil)
    }

    // MARK: When to send

    @Test("Sends again only when something the phone needs has changed")
    func syncMark() {
        let first = record(), other = record("com.example.beta", udid: "OTHER")
        let mark = PhoneClient.SyncMark(records: [first, other], on: Fixtures.udid, account: account, isSignedIn: true)
        func isCurrent(_ records: [InstallRecord], _ account: PhoneTransfer.Account?, signedIn: Bool = true) -> Bool {
            mark.isCurrent(records: records, on: Fixtures.udid, account: account, isSignedIn: signedIn)
        }
        #expect(isCurrent([first, other], account))
        #expect(isCurrent([first], account, signedIn: false))
        // Signed out on the Mac: nothing new for the phone.
        #expect(isCurrent([first], nil))
        // What only the Mac uses does not count.
        var noted = first
        noted.refreshProblem = "waiting"
        noted.keptIPAURL = URL(fileURLWithPath: "/tmp/a.ipa")
        #expect(isCurrent([noted], account))

        var renewed = first
        renewed.expiresAt = first.expiresAt?.addingTimeInterval(86_400)
        #expect(!isCurrent([renewed], account))
        #expect(!isCurrent([], account))
        #expect(!isCurrent([first, record("com.example.gamma")], account))
        var otherAccount = account
        otherAccount.email = "other@example.com"
        #expect(!isCurrent([first], otherAccount))
    }

    @Test("A session that was missing before is sent once there is one")
    func syncMarkSession() {
        let mark = PhoneClient.SyncMark(records: [], on: Fixtures.udid, account: account, isSignedIn: false)
        #expect(mark.isCurrent(records: [], on: Fixtures.udid, account: account, isSignedIn: false))
        #expect(!mark.isCurrent(records: [], on: Fixtures.udid, account: account, isSignedIn: true))
    }

    // MARK: Records

    @Test("Records without a certificate serial still decode")
    func oldRecord() throws {
        var signed = record()
        signed.certificateSerial = "1A2B3C"
        let data = try PhoneTransferCoding.encode(signed)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json.removeValue(forKey: "certificateSerial") as? String == "1A2B3C")
        let old = try PhoneTransferCoding.decode(InstallRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.id == signed.id && old.certificateSerial == nil)
    }

    @Test("Installs remember the certificate's serial")
    func recordedSerial() {
        let app = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        for (mode, expected) in [(SigningMode.appleID, "1A2B3C"), (.certificate, nil)] {
            let model = AppModel(library: [app])
            model.recordInstall(libraryID: app.id, device: phone, request: InstallRequest(mode: mode, device: phone),
                                bundleIdentifier: app.bundleIdentifier, expiresAt: Date(), version: "1.0",
                                ipaURL: URL(fileURLWithPath: "/tmp/a.ipa"), certificateSerial: "1A2B3C")
            #expect(model.installRecords.first?.certificateSerial == expected)
        }
        var certificate = Fixtures.certificate()
        certificate.serialNumber = "AB12"
        let model = AppModel(library: [app])
        model.recordInstall(libraryID: app.id, device: phone,
                            request: InstallRequest(mode: .certificate, certificate: certificate, device: phone),
                            bundleIdentifier: app.bundleIdentifier, version: "1.0", ipaURL: URL(fileURLWithPath: "/tmp/a.ipa"))
        #expect(model.installRecords.first?.certificateSerial == "AB12")
    }

    // MARK: Certificates of the phone

    private func signedOnPhone(serial: String = "AB12", days: Double = 1) -> InstallRecord {
        var install = install(of: record(), version: "2.0", days: days)
        (install.mode, install.certificateID, install.certificateName) = (.certificate, nil, "Phone")
        (install.certificateSerial, install.applicationIdentifier) = (serial, "\(Fixtures.teamID).*")
        return install
    }

    @Test("The Mac's certificate stays with a record only while the serial is the same")
    func adoptsCertificates() {
        var mine = record()
        (mine.mode, mine.certificateID, mine.certificateName, mine.certificateSerial) = (.certificate, UUID(), "Mac", "0AB12")
        let same = mine.adopting(signedOnPhone())
        #expect(same.certificateID == mine.certificateID && same.certificateName == "Mac")
        let other = mine.adopting(signedOnPhone(serial: "CD34"))
        #expect(other.certificateID == nil && other.certificateName == "Phone" && other.certificateSerial == "CD34")
        let fromAppleID = record().adopting(signedOnPhone())
        #expect(fromAppleID.mode == .certificate && fromAppleID.certificateID == nil)
    }

    @Test("What the phone signed is renewed only with the same certificate, and never for a shorter time")
    func renewsPhoneSigned() {
        func model(serial: String?, identifier: String = "\(Fixtures.teamID).*", days: Double) -> AppModel {
            var certificate = Fixtures.certificate()
            certificate.serialNumber = serial
            certificate.provisionFileName = "test-\(UUID().uuidString).mobileprovision"
            certificate.expirationDate = Date().addingTimeInterval(days * 86_400)
            let model = AppModel(devices: [phone])
            model.certificates = [certificate]
            model.profileIdentifiers[certificate.provisionFileName!] = identifier
            return model
        }
        var signed = signedOnPhone()
        signed.expiresAt = Date().addingTimeInterval(10 * 86_400)
        for manual in [true, false] {
            #expect(model(serial: "AB12", days: 20).refreshCertificate(for: signed, manual: manual) != nil)
            #expect(model(serial: "AB12", days: 5).refreshCertificate(for: signed, manual: manual) == nil)
            #expect(model(serial: "CD34", days: 20).refreshCertificate(for: signed, manual: manual) == nil)
            #expect(model(serial: nil, days: 20).refreshCertificate(for: signed, manual: manual) == nil)
            #expect(model(serial: "AB12", identifier: "OTHER.*", days: 20).refreshCertificate(for: signed, manual: manual) == nil)
        }
        #expect(model(serial: "CD34", days: 20).phoneCertificateProblem(signed) != nil)
        #expect(model(serial: "AB12", days: 5).phoneCertificateProblem(signed) == nil)
        // The Mac's own installs are not affected.
        signed.certificateID = UUID()
        #expect(model(serial: "CD34", days: 20).refreshCertificate(for: signed, manual: false) != nil)
        #expect(model(serial: "CD34", days: 20).phoneCertificateProblem(signed) == nil)
    }

    @Test("Preen on the phone can always be installed again, and another build is an update")
    func offersUpdate() {
        #expect(PhoneClient.offer(bundled: "0.6", installed: "0.5.1", isSameFile: nil) == .update)
        #expect(PhoneClient.offer(bundled: "0.5.1", installed: "0.5.1", isSameFile: false) == .update)
        #expect(PhoneClient.offer(bundled: "0.5.1", installed: "0.5.1", isSameFile: true) == .reinstall)
        #expect(PhoneClient.offer(bundled: "0.5.1", installed: "0.5.1", isSameFile: nil) == .reinstall)
        #expect(PhoneClient.offer(bundled: "0.5", installed: "0.5.1", isSameFile: false) == .reinstallPublished)
    }

    @Test("The key for the phone app is the one for the Mac app's updates")
    func sameSigningKey() {
        #expect(Bundle(for: DownloadManager.self).object(forInfoDictionaryKey: "SUPublicEDKey") as? String == PhoneAppFeed.publicKey)
    }

    @Test("A phone hears of a new phone app in the Mac's Preen")
    func newReleaseIsSent() {
        let old = PhoneAppRelease(version: "0.5.1", build: "202612290100")
        let new = PhoneAppRelease(version: "0.5.1", build: "202612290200")
        #expect(new.isNewer(than: old) && !old.isNewer(than: new) && !old.isNewer(than: old))
        #expect(PhoneAppRelease(version: "0.10", build: "1").isNewer(than: new))
        #expect(!PhoneAppRelease(version: "0.5", build: "9").isNewer(than: PhoneAppRelease(version: "0.5.1", build: "1")))
        let mark = PhoneClient.SyncMark(records: [], on: "A", account: nil, isSignedIn: false, phoneApp: old)
        #expect(mark.isCurrent(records: [], on: "A", account: nil, isSignedIn: false, phoneApp: old))
        #expect(mark.isCurrent(records: [], on: "A", account: nil, isSignedIn: false))
        #expect(!mark.isCurrent(records: [], on: "A", account: nil, isSignedIn: false, phoneApp: new))
    }

    // MARK: Options and icons

    /// A picture of one color.
    private func picture(_ shade: CGFloat, width: Int = 600, height: Int = 400) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: shade, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func temporaryStore() -> SigningFileStore {
        SigningFileStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("PreenTests-\(UUID().uuidString)/Preen/SigningFiles", isDirectory: true))
    }

    @Test("Options chosen on the phone are taken over, the Mac's own stay")
    func adoptsOptions() {
        var mine = record()
        (mine.installedVersion, mine.appName, mine.options.displayName) = ("1.0", "Old", "Old")
        mine.options.supportOlderOS = true
        mine.options.injections = [URL(fileURLWithPath: "/tmp/a.dylib")]
        mine.options.entitlementsURL = URL(fileURLWithPath: "/tmp/a.plist")
        mine.options.iconURL = URL(fileURLWithPath: "/tmp/a.png")
        mine.options.plistOverrides = [InfoPlistOverride(key: "A", value: "B")]

        var update = install(of: mine, version: "2.0")
        (update.appName, update.options) = ("Alpha", .none)
        update.options.bundleVersion = "9"
        // An earlier phone app says nothing about them.
        let silent = mine.adopting(update)
        #expect(silent.options == mine.options && silent.appName == "Old")

        update.optionsSetOnPhone = true
        let taken = mine.adopting(update)
        #expect(taken.options.displayName.isEmpty && taken.appName == "Alpha" && !taken.options.supportOlderOS)
        #expect(taken.options.iconURL == nil && taken.options.bundleVersion == "9")
        #expect(taken.options.injections == mine.options.injections && taken.options.entitlementsURL == mine.options.entitlementsURL)
        #expect(taken.options.plistOverrides == mine.options.plistOverrides && taken.optionsSetOnPhone == nil)
        // The next version starts without the version number.
        #expect(InstallHistory.options(from: taken, installing: "3.0").bundleVersion.isEmpty)
    }

    @Test("An icon chosen on the phone is stored like the Mac's own, and sent back by its id")
    func iconFromPhone() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let png = try #require(SharedIcon.png(from: picture(1)))
        let icon = SharedIcon(id: SharedIcon.id(of: png), png: png)
        let mine = record()
        var update = install(of: mine, version: "2.0")
        (update.options.iconID, update.optionsSetOnPhone) = (icon.id, true)
        let merged = PhoneClient.merging(PhoneState(renewals: [], installs: [update]), into: [mine], on: Fixtures.udid)
        let stored = PhoneClient.storingIcons([icon], in: merged, store: store)
        let url = try #require(stored[0].options.iconURL)
        #expect(store.contains(url) && stored[0].options.iconID == nil)
        #expect(try Data(contentsOf: url) == png)
        // Told again, nothing changes.
        #expect(PhoneClient.storingIcons([icon], in: [stored[0].adopting(update)], store: store)[0].options == stored[0].options)
        #expect(PhoneClient.storingIcons(nil, in: [stored[0].adopting(update)], store: store)[0].options == stored[0].options)

        let transfer = PhoneClient.transfer(for: phone, records: stored, account: nil)
        let known = PhoneClient.addingIcons(to: transfer, known: [icon.id])
        #expect(known.records[0].options.iconID == icon.id && known.icons == [])

        // Neither a missing nor a broken picture takes the Mac's icon away.
        var other = update
        other.options.iconID = String(repeating: "b", count: 32)
        for icons in [nil, [SharedIcon(id: other.options.iconID!, png: Data("text".utf8))]] {
            #expect(PhoneClient.storingIcons(icons, in: [stored[0].adopting(other)], store: store)[0].options.iconURL == url)
        }
        // Cleared on the phone.
        other.options.iconID = nil
        #expect(PhoneClient.storingIcons(nil, in: [stored[0].adopting(other)], store: store)[0].options.iconURL == nil)
    }

    @Test("An icon of the Mac is sent once, small, and does not make the sync run again")
    func iconToPhone() throws {
        let store = temporaryStore()
        let folder = store.directory.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.png")
        try picture(1, width: 1_500, height: 1_100).write(to: file)
        var mine = record(), second = record("com.example.beta"), broken = record("com.example.gamma")
        (mine.options.iconURL, second.options.iconURL) = (file, file)
        broken.options.iconURL = folder.appendingPathComponent("missing.png")
        let records = [mine, second, broken]

        let transfer = PhoneClient.addingIcons(to: PhoneClient.transfer(for: phone, records: records, account: nil), known: [])
        let icon = try #require(transfer.icons?.first)
        #expect(transfer.icons?.count == 1 && icon.isValid)
        let image = try #require(NSBitmapImageRep(data: icon.png))
        #expect(image.pixelsWide == 512 && image.pixelsHigh == 512)
        #expect(transfer.records.map(\.options.iconID) == [icon.id, icon.id, nil])
        // Earlier phone apps go by the path.
        #expect(transfer.records.allSatisfy { $0.options.iconURL != nil })

        let mark = PhoneClient.SyncMark(records: transfer.records, on: Fixtures.udid, account: nil, isSignedIn: false)
        func isCurrent(_ records: [InstallRecord]) -> Bool {
            mark.isCurrent(records: records, on: Fixtures.udid, account: nil, isSignedIn: false)
        }
        #expect(isCurrent(records))
        mine.options.iconURL = try store.keeping(mine.options).iconURL
        #expect(!isCurrent([mine, second, broken]))
    }

    @Test("A phone's choice reaches the model once")
    func adoptsIconInModel() throws {
        let png = try #require(SharedIcon.png(from: picture(0.5)))
        let mine = record()
        var update = install(of: mine, version: "2.0")
        (update.options.iconID, update.options.displayName, update.appName) = (SharedIcon.id(of: png), "New", "New")
        update.optionsSetOnPhone = true
        let state = PhoneState(renewals: [], installs: [update], icons: [SharedIcon(id: SharedIcon.id(of: png), png: png)])
        let model = AppModel(devices: [phone])
        model.installRecords = [mine]
        model.adopt(state, from: Fixtures.udid)
        let taken = try #require(model.installRecords.first)
        #expect(taken.appName == "New" && taken.options.iconID == nil)
        #expect(try taken.options.iconURL.map { try Data(contentsOf: $0) } == png)
        model.adopt(state, from: Fixtures.udid)
        #expect(model.installRecords == [taken])
    }
}
