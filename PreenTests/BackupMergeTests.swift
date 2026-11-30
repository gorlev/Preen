// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@Suite("Backup merge rules")
struct BackupMergeTests {

    @Test("Sources merge by URL, ignoring case, spaces and trailing slashes")
    func sources() {
        let new = BackupMerge.newSourceURLs(
            backup: ["https://a.example/", "https://B.example", " https://c.example// ", "https://c.example",
                     "https://d.example/apps.json"],
            existing: ["https://a.example", "https://b.example/"])
        #expect(new == [" https://c.example// ", "https://d.example/apps.json"])
    }

    @Test("Library apps already present map to the local entry")
    func libraryPlan() {
        let manifest = Fixtures.manifest()
        let localAlpha = manifest.library[0].app.withID(UUID())
        let plan = BackupMerge.libraryPlan(backup: manifest.library, existing: [localAlpha])
        #expect(plan.toAdd.map(\.app.bundleIdentifier) == ["com.example.beta"])
        #expect(plan.idMap[manifest.library[0].app.id] == localAlpha.id)
        #expect(plan.idMap[manifest.library[1].app.id] == manifest.library[1].app.id)
    }

    @Test("iOS and tvOS builds with one bundle ID are different apps")
    func platformsKeptApart() {
        let ios = Fixtures.libraryApp("Player", bundleID: "com.example.player", platform: .ios)
        let tv = Fixtures.libraryApp("Player", bundleID: "com.example.player", platform: .tvos)
        let unknown = Fixtures.libraryApp("Player", bundleID: "com.example.player", platform: nil)
        #expect(!BackupMerge.isSameApp(ios, tv))
        #expect(BackupMerge.isSameApp(ios, unknown))
        let plan = BackupMerge.libraryPlan(backup: [BackupLibraryApp(app: tv, ipaEntry: nil, ipaFileName: nil)],
                                           existing: [ios])
        #expect(plan.toAdd.count == 1)
    }

    @Test("An added app gets a new id when its id is taken locally")
    func takenID() {
        let backupApp = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        let localOther = Fixtures.libraryApp("Other", bundleID: "com.example.other", id: backupApp.id)
        let plan = BackupMerge.libraryPlan(backup: [BackupLibraryApp(app: backupApp, ipaEntry: nil, ipaFileName: nil)],
                                           existing: [localOther])
        let added = plan.toAdd.first?.app
        #expect(added?.id != backupApp.id)
        #expect(plan.idMap[backupApp.id] == added?.id)
    }

    @Test("Duplicates inside one backup are added once")
    func duplicatesInBackup() {
        let a = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        let b = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        let plan = BackupMerge.libraryPlan(backup: [a, b].map { BackupLibraryApp(app: $0, ipaEntry: nil, ipaFileName: nil) },
                                           existing: [])
        #expect(plan.toAdd.count == 1)
        #expect(plan.idMap[b.id] == a.id)
    }

    @Test("Certificates match by content hash")
    func certificates() {
        let manifest = Fixtures.manifest()
        let localID = UUID()
        let map = BackupMerge.certificateMatches(backup: manifest.certificates,
                                                 localHashes: [localID: manifest.certificates[0].contentHash])
        #expect(map == [manifest.certificates[0].certificate.id: localID])
        #expect(BackupMerge.certificateMatches(backup: manifest.certificates, localHashes: [UUID(): "other"]).isEmpty)
    }

    @Test("Install records merge without duplicates and point at local ids")
    func installRecords() {
        let manifest = Fixtures.manifest()
        let localAlpha = manifest.library[0].app.withID(UUID())
        let plan = BackupMerge.libraryPlan(backup: manifest.library, existing: [localAlpha])
        let localCert = UUID()
        let certMap = BackupMerge.certificateMatches(backup: manifest.certificates,
                                                     localHashes: [localCert: manifest.certificates[0].contentHash])
        var existing = manifest.installRecords[0]
        existing.id = UUID()
        let records = BackupMerge.newInstallRecords(backup: manifest.installRecords, existing: [existing],
                                                    libraryIDs: plan.idMap, certificateIDs: certMap)
        #expect(records.count == 1)
        #expect(records.first?.bundleIdentifier == "com.example.beta")
        #expect(records.first?.libraryAppID == plan.idMap[manifest.installRecords[1].libraryAppID])
        #expect(records.first?.certificateID == localCert)
    }

    @Test("Settings are captured and applied with the certificate moved to its local id")
    func settings() throws {
        // Throwaway preference domains, removed again; never the app's own.
        let suite = "preen.tests.backup.\(UUID().uuidString)"
        let from = try #require(UserDefaults(suiteName: suite + ".a"))
        let to = try #require(UserDefaults(suiteName: suite + ".b"))
        defer {
            from.removePersistentDomain(forName: suite + ".a")
            to.removePersistentDomain(forName: suite + ".b")
        }
        let oldID = UUID(), newID = UUID()
        from.set(false, forKey: AutoRefreshSettings.enabledKey)
        from.set(4, forKey: AutoRefreshSettings.daysBeforeKey)
        from.set("https://anisette.example", forKey: AppleIDSettings.anisetteKey)
        from.set(oldID.uuidString, forKey: BackupSettings.defaultCertificateKey)
        let captured = BackupSettings.capture(from: from)
        captured.apply(to: to, certificateIDs: [oldID: newID])
        #expect(to.object(forKey: AutoRefreshSettings.enabledKey) as? Bool == false)
        #expect(to.integer(forKey: AutoRefreshSettings.daysBeforeKey) == 4)
        #expect(to.string(forKey: AppleIDSettings.anisetteKey) == "https://anisette.example")
        #expect(to.string(forKey: BackupSettings.defaultCertificateKey) == newID.uuidString)
        #expect(to.object(forKey: UpdateSettings.enabledKey) == nil)
    }
}
