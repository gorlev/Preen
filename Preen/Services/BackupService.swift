// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// Declared as an exported type in Info.plist; looked up by extension so
    /// the open and save panels work even before Launch Services knows it.
    static let preenBackup = UTType(filenameExtension: BackupFormat.fileExtension, conformingTo: .data)
        ?? UTType(exportedAs: "com.preen.backup", conformingTo: .data)
}

/// What to restore from a backup.
struct BackupRestoreSelection: Equatable {
    var sources = true
    var settings = true
    var certificates = true
    var installs = true
    var library = true

    var isEmpty: Bool { !(sources || settings || certificates || installs || library) }
}

/// What a restore changed, for the closing message.
struct BackupRestoreResult: Equatable {
    var sources = 0
    var certificates = 0
    var installs = 0
    var libraryApps = 0
    var settings = false
    var languageChanged = false
    /// Certificates that could not be imported again, with the reason.
    var failures: [String] = []
}

extension AppModel {
    /// Total size of the Library's .ipa files on disk, for the size warning.
    var libraryIPABytes: Int64 {
        library.reduce(0) { total, app in
            guard let url = app.localIPAURL,
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return total }
            return total + Int64(size)
        }
    }

    // MARK: Creating

    /// Writes an encrypted backup to `url`. Secrets only ever exist in memory
    /// and inside the encrypted file; the file is written next to its final
    /// place and moved there once complete.
    func createBackup(at url: URL, password: String, includeIPAs: Bool,
                      progress: @escaping @Sendable (Double) -> Void) async throws {
        let store = certStore
        var certificateFiles: [(entry: String, url: URL)] = []
        var backupCertificates: [BackupCertificate] = []
        for cert in certificates {
            // Without its file or password a certificate cannot be imported again.
            // One whose password may not be read stops the backup instead of
            // being left out of it unnoticed.
            guard let p12Name = cert.p12FileName,
                  let p12 = try? Data(contentsOf: store.fileURL(p12Name)),
                  let p12Password = try Keychain.password(for: cert.id) else { continue }
            let p12Entry = "certificates/\(cert.id.uuidString).p12"
            certificateFiles.append((p12Entry, store.fileURL(p12Name)))
            var provisionEntry: String?
            if let provisionName = cert.provisionFileName,
               FileManager.default.fileExists(atPath: store.fileURL(provisionName).path) {
                provisionEntry = "certificates/\(cert.id.uuidString).mobileprovision"
                certificateFiles.append((provisionEntry!, store.fileURL(provisionName)))
            }
            let extraFiles = store.extraProfileFiles(of: cert).map { (entry: "certificates/\($0.lastPathComponent)", url: $0) }
            certificateFiles += extraFiles
            backupCertificates.append(BackupCertificate(
                certificate: cert, p12Password: p12Password, p12Entry: p12Entry,
                provisionEntry: provisionEntry, extraProfileEntries: extraFiles.isEmpty ? nil : extraFiles.map(\.entry),
                contentHash: BackupCertificate.hash(of: p12)))
        }

        var ipaFiles: [(entry: String, url: URL)] = []
        let backupLibrary = library.map { app -> BackupLibraryApp in
            var item = BackupLibraryApp(app: app, ipaEntry: nil, ipaFileName: app.localIPAURL?.lastPathComponent)
            if includeIPAs, let ipa = app.localIPAURL, FileManager.default.fileExists(atPath: ipa.path) {
                item.ipaEntry = "ipa/\(app.id.uuidString).ipa"
                ipaFiles.append((item.ipaEntry!, ipa))
            }
            return item
        }

        let signingFiles = SigningFileStore.standard.files(usedBy: installRecords.map(\.options))
            .enumerated().map { (entry: "signing/\($0.offset)", path: $0.element.path, url: $0.element.url) }

        let manifest = BackupManifest(
            createdAt: Date(),
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            sourceURLs: persistedURLStrings,
            tweakRepoURLs: persistedTweakRepoURLs,
            settings: BackupSettings.capture(from: .standard),
            certificates: backupCertificates,
            installRecords: installRecords,
            library: backupLibrary,
            signingFiles: signingFiles.map { BackupSigningFile(entry: $0.entry, path: $0.path) })

        let files = certificateFiles + signingFiles.map { ($0.entry, $0.url) } + ipaFiles
        try await Task.detached(priority: .userInitiated) {
            var manifestData = try manifest.encoded()
            defer { manifestData.wipe() }
            let total = Double(manifestData.count) + files.reduce(0) { sum, file in
                sum + Double((try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }

            let partial = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).partial")
            guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            do {
                let handle = try FileHandle(forWritingTo: partial)
                defer { try? handle.close() }
                let writer = try BackupWriter(sink: BackupFileSink(handle), password: password)
                writer.onProgress = { written in progress(min(1, Double(written) / max(total, 1))) }
                try writer.addEntry(name: BackupManifest.entryName, data: manifestData)
                for file in files {
                    try Task.checkCancellation()
                    try writer.addEntry(name: file.entry, fileAt: file.url)
                }
                try writer.finish()
                try handle.synchronize()
                if FileManager.default.fileExists(atPath: url.path) {
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: partial)
                } else {
                    try FileManager.default.moveItem(at: partial, to: url)
                }
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
        }.value
    }

    // MARK: Reading

    /// Checks the password and reads the backup's summary.
    nonisolated static func readBackupManifest(at url: URL, password: String) async throws -> BackupManifest {
        try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let reader = try BackupReader(source: BackupFileSource(handle), password: password)
            guard let first = try reader.nextEntry(), first.name == BackupManifest.entryName,
                  first.size <= 64 << 20 else { throw BackupError.corrupted }
            var data = try reader.readEntryData()
            defer { data.wipe() }
            return try BackupManifest.decode(data)
        }.value
    }

    // MARK: Restoring

    /// Restores the chosen parts of a backup, merging with what is already
    /// here: sources by URL, certificates by content, install records by app
    /// and device, Library apps by bundle id. The whole file is read and
    /// verified before anything changes.
    func restoreBackup(at url: URL, password: String, manifest: BackupManifest,
                       selection: BackupRestoreSelection,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> BackupRestoreResult {
        let store = certStore
        var localHashes: [UUID: String] = [:]
        for cert in certificates {
            if let name = cert.p12FileName, let data = try? Data(contentsOf: store.fileURL(name)) {
                localHashes[cert.id] = BackupCertificate.hash(of: data)
            }
        }
        var certificateIDs = BackupMerge.certificateMatches(backup: manifest.certificates, localHashes: localHashes)
        let certificatesToImport = selection.certificates
            ? manifest.certificates.filter { certificateIDs[$0.certificate.id] == nil } : []
        let libraryPlan = BackupMerge.libraryPlan(backup: manifest.library, existing: library)
        let appsToAdd = selection.library ? libraryPlan.toAdd : []

        // Phase 1: read and verify the whole file, keeping certificate files
        // in memory and writing wanted .ipa files to the downloads folder.
        let certEntries = Set(certificatesToImport.flatMap { [$0.p12Entry, $0.provisionEntry].compactMap { $0 } }
            + (selection.certificates ? manifest.certificates.flatMap { $0.extraProfileEntries ?? [] } : []))
        var ipaNames: [String: String] = [:]
        for item in appsToAdd {
            if let entry = item.ipaEntry { ipaNames[entry] = item.ipaFileName ?? "\(item.app.id.uuidString).ipa" }
        }
        let wantedIPANames = ipaNames
        let signingStore = SigningFileStore.standard
        var signingTargets: [String: URL] = [:]
        if selection.installs {
            for file in manifest.signingFiles ?? [] {
                guard let target = signingStore.destination(forBackupPath: file.path),
                      !FileManager.default.fileExists(atPath: target.path) else { continue }
                signingTargets[file.entry] = target
            }
        }
        let wantedSigningFiles = signingTargets
        let downloads = DownloadManager.downloadsDirectory()
        let totalBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Double.init) ?? 1

        var (certFiles, ipaURLs) = try await Task.detached(priority: .userInitiated) {
            () -> ([String: Data], [String: URL]) in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let reader = try BackupReader(source: BackupFileSource(handle), password: password)
            var certFiles: [String: Data] = [:]
            var ipaURLs: [String: URL] = [:]
            var written: [URL] = []
            var done = 0.0
            do {
                while let entry = try reader.nextEntry() {
                    try Task.checkCancellation()
                    if certEntries.contains(entry.name), entry.size <= 16 << 20 {
                        certFiles[entry.name] = try reader.readEntryData()
                    } else if let name = wantedIPANames[entry.name] {
                        let target = Self.uniqueFileURL(in: downloads, name: name)
                        FileManager.default.createFile(atPath: target.path, contents: nil)
                        ipaURLs[entry.name] = target
                        let out = try FileHandle(forWritingTo: target)
                        defer { try? out.close() }
                        try reader.copyEntry(to: BackupFileSink(out)) { count in
                            done += Double(count)
                            progress(min(1, done / totalBytes))
                        }
                    } else if let target = wantedSigningFiles[entry.name] {
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                                withIntermediateDirectories: true)
                        FileManager.default.createFile(atPath: target.path, contents: nil)
                        written.append(target)
                        let out = try FileHandle(forWritingTo: target)
                        defer { try? out.close() }
                        try reader.copyEntry(to: BackupFileSink(out)) { _ in }
                    } else {
                        try reader.skipEntry()
                    }
                    done += Double(min(entry.size, 16 << 20))
                    progress(min(1, done / totalBytes))
                }
            } catch {
                for url in written { try? FileManager.default.removeItem(at: url) }
                for url in ipaURLs.values { try? FileManager.default.removeItem(at: url) }
                for key in certFiles.keys { certFiles[key]?.wipe() }
                throw error
            }
            return (certFiles, ipaURLs)
        }.value
        defer { for key in certFiles.keys { certFiles[key]?.wipe() } }

        // Phase 2: merge.
        var result = BackupRestoreResult()

        let extraEntries = Set(manifest.certificates.flatMap { $0.extraProfileEntries ?? [] })
        let extraProfiles = certFiles.filter { extraEntries.contains($0.key) }
        func addExtraProfiles(of item: BackupCertificate, to cert: SigningCertificate) async {
            let files = (item.extraProfileEntries ?? []).compactMap { extraProfiles[$0] }
            result.failures += await restoreExtraProfiles(files, to: cert.id).map { "\(item.certificate.name): \($0)" }
        }
        if selection.certificates {
            for item in manifest.certificates {
                guard let cert = certificates.first(where: { $0.id == certificateIDs[item.certificate.id] }) else { continue }
                await addExtraProfiles(of: item, to: cert)
            }
        }
        for item in certificatesToImport {
            guard let p12 = certFiles[item.p12Entry] else { continue }
            do {
                let cert = try await importCertificate(p12Data: p12, password: item.p12Password,
                                                       provisionData: item.provisionEntry.flatMap { certFiles[$0] },
                                                       extraProfiles: { await addExtraProfiles(of: item, to: $0) })
                certificateIDs[item.certificate.id] = cert.id
                result.certificates += 1
            } catch {
                result.failures.append("\(item.certificate.name): \(describe(error))")
            }
        }

        var libraryIDs = libraryPlan.idMap
        if selection.library {
            let added = appsToAdd.map { item -> LibraryApp in
                var app = item.app
                if let entry = item.ipaEntry, let restored = ipaURLs[entry] {
                    app.localIPAURL = restored
                } else if let original = app.localIPAURL,
                          !FileManager.default.fileExists(atPath: original.path) {
                    // The file stayed on the other Mac; keep the entry so it
                    // can be downloaded again from its source.
                    app.localIPAURL = nil
                }
                return app
            }
            if !added.isEmpty { library += added }
            result.libraryApps = added.count
        } else {
            // Only point records at apps that really exist here.
            let local = Set(library.map(\.id))
            libraryIDs = libraryIDs.filter { local.contains($0.value) }
        }
        ipaURLs.removeAll()

        if selection.installs {
            let added = BackupMerge.newInstallRecords(backup: manifest.installRecords, existing: installRecords,
                                                      libraryIDs: libraryIDs, certificateIDs: certificateIDs)
                .map { record in
                    var copy = record
                    copy.options = signingStore.relocating(record.options)
                    return copy
                }
            if !added.isEmpty { installRecords += added }
            result.installs = added.count
        }

        if selection.settings {
            let languagesBefore = UserDefaults.standard.array(forKey: BackupSettings.languagesKey) as? [String]
            manifest.settings.apply(to: .standard, certificateIDs: certificateIDs)
            if let id = manifest.settings.defaultCertificateID.flatMap({ certificateIDs[$0] }),
               certificates.contains(where: { $0.id == id }) {
                defaultCertificateID = id
            }
            configureAppleID()
            result.settings = true
            result.languageChanged = manifest.settings.languages != nil
                && manifest.settings.languages != languagesBefore
        }

        if selection.sources {
            let added = BackupMerge.newSourceURLs(backup: manifest.sourceURLs, existing: persistedURLStrings)
            if !added.isEmpty {
                persistedURLStrings += added
                Task { await refreshSources() }
            }
            let repos = BackupMerge.newSourceURLs(backup: manifest.tweakRepoURLs ?? [], existing: persistedTweakRepoURLs)
            if !repos.isEmpty {
                persistedTweakRepoURLs += repos
                Task { await refreshTweakRepos() }
            }
            result.sources = added.count + repos.count
        }
        return result
    }

    /// Adds what a backup has beyond the profiles here. Returns why some could
    /// not be added; that a later one is here already is no problem.
    func restoreExtraProfiles(_ files: [Data], to id: SigningCertificate.ID) async -> [String] {
        var problems: [String] = []
        for data in files {
            do { try await addExtraProfile(data, to: id) } catch CertificateImportError.profileOlder {} catch {
                problems.append(error.localizedDescription)
            }
        }
        return problems
    }

    nonisolated private static func uniqueFileURL(in directory: URL, name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-")
        var url = directory.appendingPathComponent(safe.isEmpty ? "app.ipa" : safe)
        if FileManager.default.fileExists(atPath: url.path) {
            let base = url.deletingPathExtension().lastPathComponent
            url = directory.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(8)).ipa")
        }
        return url
    }
}
