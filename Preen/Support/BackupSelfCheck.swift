// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

#if DEBUG
/// Debug-only check of the backup format, run with
///
///     PREEN_BACKUP_SELFCHECK=1 Preen.app/Contents/MacOS/Preen
///
/// It round-trips sample backups in memory and through a temporary file
/// (encrypted only), checks that a wrong password, a damaged byte, a cut-off
/// file and a foreign file are all refused, and checks the merge rules.
/// Prints one line per check and exits with status 0 when all pass. Nothing
/// real (library, certificates, Keychain, settings) is changed.
enum BackupSelfCheck {
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["PREEN_BACKUP_SELFCHECK"] == "1"
    }

    static func runAndExit() -> Never {
        var failures = 0
        func check(_ name: String, _ body: () throws -> Bool) {
            let start = Date()
            let ok: Bool
            do { ok = try body() } catch { print("  error: \(error)"); ok = false }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            print("\(ok ? "PASS" : "FAIL")  \(name)  (\(ms) ms)")
            if !ok { failures += 1 }
        }
        func refuses(_ expected: BackupError, _ body: () throws -> Void) -> Bool {
            do { try body() } catch let error as BackupError {
                if error != expected { print("  got \(error), expected \(expected)") }
                return error == expected
            } catch { print("  got \(error)"); return false }
            print("  no error, expected \(expected)")
            return false
        }

        let fast: UInt32 = 10_000  // the lowest allowed count keeps the many checks quick
        let password = "doğru parola 123"
        let manifestData = (try? sampleManifest().encoded()) ?? Data()
        // 2.5 chunks of random bytes, so entries span chunk boundaries.
        let big = Data.random(count: BackupFormat.chunkSize * 5 / 2)
        let items: [BackupArchive.Item] = [
            .init(name: BackupManifest.entryName, data: manifestData),
            .init(name: "certificates/a.p12", data: Data.random(count: 3_000)),
            .init(name: "empty", data: Data()),
            .init(name: "ipa/big.ipa", data: big)
        ]

        var archive = Data()
        check("encrypt and decrypt round trip") {
            archive = try BackupArchive.encrypt(items, password: password, iterations: fast)
            return try BackupArchive.decrypt(archive, password: password) == items
        }
        check("plaintext is not visible in the file") {
            archive.range(of: Data("certificates/a.p12".utf8)) == nil
                && archive.range(of: Data("p12-password-sample".utf8)) == nil
        }
        check("wrong password is refused") {
            refuses(.wrongPassword) { _ = try BackupArchive.decrypt(archive, password: "yanlış parola") }
        }
        check("precomposed and decomposed passwords match") {
            let decomposed = password.decomposedStringWithCanonicalMapping
            return try BackupArchive.decrypt(archive, password: decomposed) == items
        }
        check("damaged byte is refused") {
            var damaged = archive
            damaged[damaged.count / 2] ^= 0x01
            return refuses(.corrupted) { _ = try BackupArchive.decrypt(damaged, password: password) }
        }
        check("edited header is refused") {
            var damaged = archive
            damaged[BackupFormat.magic.count + 5] ^= 0x01  // low byte of the iteration count
            do { _ = try BackupArchive.decrypt(damaged, password: password); return false } catch { return true }
        }
        check("missing last chunk is refused") {
            // Drop the final record: the chunk before it was not sealed as last.
            let reader = BackupMemoryBuffer(archive)
            _ = try BackupHeader.read(from: reader)
            var offset = archive.count - (try reader.read(upTo: Int.max)).count
            var lastStart = offset
            while offset < archive.count {
                lastStart = offset
                offset += 4 + Int(archive.readBigEndianUInt32(at: offset))
            }
            let cut = archive.prefix(lastStart)
            return refuses(.corrupted) { _ = try BackupArchive.decrypt(Data(cut), password: password) }
        }
        check("cut-off file is refused") {
            refuses(.corrupted) { _ = try BackupArchive.decrypt(archive.prefix(archive.count - 10), password: password) }
        }
        check("foreign file is refused") {
            refuses(.notABackup) { _ = try BackupArchive.decrypt(Data("PK\u{3}\u{4} not a backup".utf8), password: password) }
                && refuses(.notABackup) { _ = try BackupArchive.decrypt(Data(), password: password) }
        }
        check("default iteration count (\(BackupFormat.defaultIterations)) round trip") {
            let small = [BackupArchive.Item(name: "x", data: Data("y".utf8))]
            let data = try BackupArchive.encrypt(small, password: password)
            return try BackupArchive.decrypt(data, password: password) == small
        }
        check("file round trip with streamed entry") {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("preen-backup-check-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let input = dir.appendingPathComponent("input.bin")
            try big.write(to: input)
            let output = dir.appendingPathComponent("test.preenbackup")
            FileManager.default.createFile(atPath: output.path, contents: nil)
            let handle = try FileHandle(forWritingTo: output)
            let writer = try BackupWriter(sink: BackupFileSink(handle), password: password, iterations: fast)
            try writer.addEntry(name: BackupManifest.entryName, data: manifestData)
            try writer.addEntry(name: "ipa/input.ipa", fileAt: input)
            try writer.finish()
            try handle.close()

            let readHandle = try FileHandle(forReadingFrom: output)
            defer { try? readHandle.close() }
            let reader = try BackupReader(source: BackupFileSource(readHandle), password: password)
            guard let first = try reader.nextEntry(), first.name == BackupManifest.entryName else { return false }
            let manifest = try BackupManifest.decode(try reader.readEntryData())
            guard let second = try reader.nextEntry(), second.size == UInt64(big.count) else { return false }
            let copy = BackupMemoryBuffer()
            try reader.copyEntry(to: copy)
            let expected = try BackupManifest.decode(manifestData)
            let end = try reader.nextEntry()
            return manifest == expected && copy.data == big && end == nil
        }
        check("manifest round trip") {
            let manifest = try sampleManifest()
            return try BackupManifest.decode(manifest.encoded()) == manifest
        }
        check("newer manifest version is refused") {
            var manifest = try sampleManifest()
            manifest.formatVersion = BackupManifest.currentFormatVersion + 1
            let data = try manifest.encoded()
            return refuses(.unsupportedVersion) { _ = try BackupManifest.decode(data) }
        }
        check("sources merge by URL") {
            BackupMerge.newSourceURLs(backup: ["https://a.example/", "https://B.example", "https://c.example"],
                                      existing: ["https://a.example", "https://b.example/"]) == ["https://c.example"]
        }
        check("library, certificates and install records merge without duplicates") {
            let manifest = try sampleManifest()
            let localApp = manifest.library[0].app.withID(UUID())
            let plan = BackupMerge.libraryPlan(backup: manifest.library, existing: [localApp])
            let certMap = BackupMerge.certificateMatches(backup: manifest.certificates,
                                                         localHashes: [UUID(): manifest.certificates[0].contentHash])
            var existing = manifest.installRecords[0]
            existing.id = UUID()
            let records = BackupMerge.newInstallRecords(backup: manifest.installRecords, existing: [existing],
                                                        libraryIDs: plan.idMap, certificateIDs: certMap)
            return plan.toAdd.count == 1
                && plan.idMap[manifest.library[0].app.id] == localApp.id
                && certMap.count == 1
                && records.count == 1
                && records[0].libraryAppID == plan.idMap[manifest.installRecords[1].libraryAppID]
        }
        check("settings capture and apply") {
            let suite = "preen.backup.selfcheck.\(UUID().uuidString)"
            guard let from = UserDefaults(suiteName: suite + ".a"), let to = UserDefaults(suiteName: suite + ".b") else {
                return false
            }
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
            return to.object(forKey: AutoRefreshSettings.enabledKey) as? Bool == false
                && to.integer(forKey: AutoRefreshSettings.daysBeforeKey) == 4
                && to.string(forKey: AppleIDSettings.anisetteKey) == "https://anisette.example"
                && to.string(forKey: BackupSettings.defaultCertificateKey) == newID.uuidString
                && to.object(forKey: UpdateSettings.enabledKey) == nil
        }

        print(failures == 0 ? "All backup checks passed." : "\(failures) backup check(s) failed.")
        exit(failures == 0 ? 0 : 1)
    }

    /// Sample data only: made-up apps, a fake certificate and a fake password.
    private static func sampleManifest() throws -> BackupManifest {
        let cert = SigningCertificate(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                                      name: "Sample Development", teamName: "Example Team",
                                      teamIdentifier: "A1B2C3D4E5",
                                      expirationDate: Date(timeIntervalSinceReferenceDate: 900_000_000),
                                      platforms: ["iOS"], p12FileName: "x.p12")
        let appA = LibraryApp(id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
                              name: "Alpha", bundleIdentifier: "com.example.alpha", version: "1.0",
                              developerName: "Example", iconSymbol: "app", tintHex: "#336699",
                              sizeBytes: 1_000, state: .installed, platform: .ios)
        let appB = LibraryApp(id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
                              name: "Beta", bundleIdentifier: "com.example.beta", version: "2.0",
                              developerName: "Example", iconSymbol: "app", tintHex: "#993366",
                              sizeBytes: 2_000, state: .downloaded, platform: .ios)
        func record(_ app: LibraryApp, udid: String) -> InstallRecord {
            InstallRecord(libraryAppID: app.id, appName: app.name, bundleIdentifier: app.bundleIdentifier,
                          deviceUDID: udid, deviceName: "iPhone", deviceKind: .iphone,
                          installedAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
                          expiresAt: Date(timeIntervalSinceReferenceDate: 800_600_000),
                          certificateID: cert.id, certificateName: cert.name, mode: .certificate,
                          options: .none, autoRefresh: true)
        }
        return BackupManifest(
            createdAt: Date(timeIntervalSinceReferenceDate: 810_000_000),
            appVersion: "0.0.0",
            sourceURLs: ["https://a.example", "https://b.example"],
            settings: BackupSettings(autoRefreshEnabled: false, autoRefreshDaysBefore: 3,
                                     anisetteServer: "https://anisette.example", defaultCertificateID: cert.id),
            certificates: [BackupCertificate(certificate: cert, p12Password: "p12-password-sample",
                                             p12Entry: "certificates/a.p12", provisionEntry: nil,
                                             contentHash: BackupCertificate.hash(of: Data("sample".utf8)))],
            installRecords: [record(appA, udid: "SAMPLE-DEVICE-1"), record(appB, udid: "SAMPLE-DEVICE-1")],
            library: [BackupLibraryApp(app: appA, ipaEntry: nil, ipaFileName: "Alpha.ipa"),
                      BackupLibraryApp(app: appB, ipaEntry: "ipa/b.ipa", ipaFileName: "Beta.ipa")])
    }
}
#endif
