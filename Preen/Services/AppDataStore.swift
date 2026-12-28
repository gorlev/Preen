// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A saved copy of an app's files and settings, taken from a device.
struct AppDataBackup: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var appName: String
    var bundleIdentifier: String
    var appVersion: String?
    var deviceName: String
    var createdAt: Date
    var sizeBytes: Int64
    /// Only the Documents folder was readable (an app with file sharing that
    /// is not signed for development).
    var documentsOnly: Bool
    /// The UDID of a device whose copy of the app was about to be replaced,
    /// until the data is back on it.
    var awaitsRestoreOn: String?
}

/// The app data backups on this Mac: one folder each, with the backend's files
/// and a description that is written last, so an unfinished one never counts.
struct AppDataStore: Sendable {
    var directory: URL

    private static let infoName = "backup.json"

    static var standard: AppDataStore {
        let base = TestEnvironment.isActive || SnapshotMode.isActive ? FileManager.default.temporaryDirectory
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppDataStore(directory: base.appendingPathComponent("Preen/AppData", isDirectory: true))
    }

    func folder(for id: AppDataBackup.ID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// The folder inside a backup that the backend fills.
    func contents(of id: AppDataBackup.ID) -> URL {
        folder(for: id).appendingPathComponent("data", isDirectory: true)
    }

    func createFolder(for id: AppDataBackup.ID) throws {
        try FileManager.default.createDirectory(at: contents(of: id), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func save(_ backup: AppDataBackup) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(backup).write(to: folder(for: backup.id).appendingPathComponent(Self.infoName),
                                         options: .atomic)
    }

    /// Finished backups, newest first.
    func all() -> [AppDataBackup] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.infoName)),
                  let backup = try? decoder.decode(AppDataBackup.self, from: data),
                  backup.id.uuidString == folder.lastPathComponent else { return nil }
            return backup
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    /// Backups of an app, whatever team it was signed with: signing with
    /// another Apple ID changes the end of the bundle id.
    func backups(of bundleIdentifier: String) -> [AppDataBackup] {
        all().filter { Self.isSameApp($0.bundleIdentifier, bundleIdentifier) }
    }

    /// The data of an app that was removed to be reinstalled but never got it
    /// back, because the install failed.
    func pendingBackup(of bundleIdentifier: String, on udid: String) -> AppDataBackup? {
        backups(of: bundleIdentifier).first { $0.awaitsRestoreOn == udid }
    }

    /// Keeps the backups but no longer restores them by themselves.
    func settlePending(of bundleIdentifier: String, on udid: String) {
        for var backup in backups(of: bundleIdentifier) where backup.awaitsRestoreOn == udid {
            backup.awaitsRestoreOn = nil
            try? save(backup)
        }
    }

    static func isSameApp(_ a: String, _ b: String) -> Bool {
        withoutTeam(a) == withoutTeam(b)
    }

    private static func withoutTeam(_ identifier: String) -> String {
        guard let dot = identifier.lastIndex(of: ".") else { return identifier }
        let base = String(identifier[..<dot])
        return InstallHistory.isSameBundle(identifier, as: base) ? base : identifier
    }

    func delete(_ id: AppDataBackup.ID) throws {
        try FileManager.default.removeItem(at: folder(for: id))
    }
}

/// Backing up an installed app's data, and putting it back.
extension AppModel {

    /// Queues a backup of the app's data.
    @discardableResult
    func backUpData(of app: DeviceApp, on device: Device) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: device.name)
        enqueue(job) { [weak self] in
            do {
                _ = try await self?.exportData(bundleIdentifier: app.bundleIdentifier, appName: app.name,
                                               appVersion: app.version, device: device, job: job, from: 0, to: 1)
                job.progress = 1
                job.stage = .done
                job.message = String(localized: "Uygulama verileri yedeklendi")
            } catch {
                job.fail(String(localized: "Veriler yedeklenemedi: \(describe(error))"))
            }
        }
        return job
    }

    /// Queues writing a backup over the app's current data.
    @discardableResult
    func restoreData(_ backup: AppDataBackup, to app: DeviceApp, on device: Device) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: device.name)
        enqueue(job) { [weak self] in
            do {
                try await self?.importData(backup, bundleIdentifier: app.bundleIdentifier, device: device,
                                           job: job, from: 0, to: 1)
                job.progress = 1
                job.stage = .done
                job.message = String(localized: "Uygulama verileri geri yüklendi")
            } catch {
                job.fail(String(localized: "Veriler geri yüklenemedi: \(describe(error))"))
            }
        }
        return job
    }

    /// Copies the app's data to this Mac. Throws unless every file was copied.
    func exportData(bundleIdentifier: String, appName: String, appVersion: String?, device: Device,
                    job: InstallJob, from: Double, to: Double) async throws -> AppDataBackup {
        let store = AppDataStore.standard
        let id = UUID()
        let udid = device.udid
        job.stage = .backingUp
        job.message = InstallJob.Stage.backingUp.label
        do {
            try store.createFolder(for: id)
            let folder = store.contents(of: id)
            let result = try await watchingAppData(job, from: from, to: to) {
                try DeviceService.exportAppData(udid: udid, bundleId: bundleIdentifier, to: folder)
            }
            try Task.checkCancellation()
            let backup = AppDataBackup(id: id, appName: appName, bundleIdentifier: bundleIdentifier,
                                       appVersion: appVersion, deviceName: device.name, createdAt: Date(),
                                       sizeBytes: result.bytes, documentsOnly: result.scope == "documents")
            try store.save(backup)
            appDataRevision += 1
            return backup
        } catch {
            try? store.delete(id)
            throw error
        }
    }

    func importData(_ backup: AppDataBackup, bundleIdentifier: String, device: Device,
                    job: InstallJob, from: Double, to: Double) async throws {
        let folder = AppDataStore.standard.contents(of: backup.id)
        let udid = device.udid
        job.stage = .restoring
        job.message = InstallJob.Stage.restoring.label
        try await watchingAppData(job, from: from, to: to) {
            try DeviceService.restoreAppData(udid: udid, bundleId: bundleIdentifier, from: folder)
        }
        AppDataStore.standard.settlePending(of: bundleIdentifier, on: udid)
    }

    func deleteDataBackup(_ backup: AppDataBackup) throws {
        try AppDataStore.standard.delete(backup.id)
        appDataRevision += 1
    }

    /// Runs a blocking backend call while its progress moves the job's bar
    /// between `from` and `to`; stopping the job stops the call.
    private func watchingAppData<T: Sendable>(_ job: InstallJob, from: Double, to: Double,
                                              _ call: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let progress = Task { @MainActor in
            while !Task.isCancelled {
                if let fraction = DeviceService.appDataProgress() {
                    job.progress = max(job.progress, from + (to - from) * fraction)
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        defer { progress.cancel() }
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) { try call() }.value
        } onCancel: {
            DeviceService.cancelAppData()
        }
    }
}
