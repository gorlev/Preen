// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit

/// The first entry of every backup: everything except the binary files,
/// which follow as their own entries.
struct BackupManifest: Codable, Equatable {
    static let entryName = "manifest.json"
    static let currentFormatVersion = 1

    var formatVersion = BackupManifest.currentFormatVersion
    var createdAt: Date
    var appVersion: String
    var sourceURLs: [String]
    /// Tweak repositories; missing in backups of older versions.
    var tweakRepoURLs: [String]?
    var settings: BackupSettings
    var certificates: [BackupCertificate]
    var installRecords: [InstallRecord]
    var library: [BackupLibraryApp]
    /// Tweaks, icons and entitlements the install records use. Missing in
    /// backups of earlier versions.
    var signingFiles: [BackupSigningFile]?

    /// App sources and tweak repositories.
    var sourceCount: Int { sourceURLs.count + (tweakRepoURLs?.count ?? 0) }

    var includesIPAFiles: Bool { library.contains { $0.ipaEntry != nil } }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> BackupManifest {
        let manifest: BackupManifest
        do {
            manifest = try JSONDecoder().decode(BackupManifest.self, from: data)
        } catch {
            throw BackupError.corrupted
        }
        guard manifest.formatVersion <= currentFormatVersion else { throw BackupError.unsupportedVersion }
        return manifest
    }
}

/// An imported certificate with what is needed to import it again.
struct BackupCertificate: Codable, Equatable {
    var certificate: SigningCertificate
    /// The p12 password from the Keychain. Only ever stored inside the
    /// encrypted part of the file.
    var p12Password: String
    var p12Entry: String
    var provisionEntry: String?
    /// Missing in backups of earlier versions, which also ignore it.
    var extraProfileEntries: [String]?
    /// SHA-256 of the p12, to recognise a certificate that is already imported.
    var contentHash: String

    static func hash(of p12: Data) -> String {
        SHA256.hash(data: p12).map { String(format: "%02x", $0) }.joined()
    }
}

struct BackupSigningFile: Codable, Equatable {
    var entry: String
    /// Below the folder of `SigningFileStore`.
    var path: String
}

struct BackupLibraryApp: Codable, Equatable {
    var app: LibraryApp
    /// Set when the .ipa file itself is in the backup.
    var ipaEntry: String?
    /// The original file name, reused when the file is restored.
    var ipaFileName: String?
}

/// The settings worth carrying to another Mac. Nil means "not set" (the
/// app's default applies), so restoring never invents a value.
struct BackupSettings: Codable, Equatable {
    var autoRefreshEnabled: Bool?
    var autoRefreshDaysBefore: Int?
    var showsMenuBarExtra: Bool?
    var checksUpdates: Bool?
    var notifiesUpdates: Bool?
    var anisetteServer: String?
    var defaultCertificateID: UUID?
    /// The `AppleLanguages` override; nil follows the system.
    var languages: [String]?

    static let defaultCertificateKey = "preen.defaultCertificateID"
    static let languagesKey = "AppleLanguages"

    static func capture(from defaults: UserDefaults) -> BackupSettings {
        BackupSettings(
            autoRefreshEnabled: defaults.object(forKey: AutoRefreshSettings.enabledKey) as? Bool,
            autoRefreshDaysBefore: defaults.object(forKey: AutoRefreshSettings.daysBeforeKey) as? Int,
            showsMenuBarExtra: defaults.object(forKey: AutoRefreshSettings.menuBarKey) as? Bool,
            checksUpdates: defaults.object(forKey: UpdateSettings.enabledKey) as? Bool,
            notifiesUpdates: defaults.object(forKey: UpdateSettings.notifyKey) as? Bool,
            anisetteServer: defaults.string(forKey: AppleIDSettings.anisetteKey),
            defaultCertificateID: defaults.string(forKey: defaultCertificateKey).flatMap(UUID.init(uuidString:)),
            // Only the app's own override, not the global list it inherits.
            languages: defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[languagesKey] as? [String]
        )
    }

    /// Writes the settings that are set. The default certificate id goes
    /// through `certificateIDs`, because a restored certificate gets a new id.
    func apply(to defaults: UserDefaults, certificateIDs: [UUID: UUID]) {
        func set(_ value: Any?, _ key: String) { if let value { defaults.set(value, forKey: key) } }
        set(autoRefreshEnabled, AutoRefreshSettings.enabledKey)
        set(autoRefreshDaysBefore, AutoRefreshSettings.daysBeforeKey)
        set(showsMenuBarExtra, AutoRefreshSettings.menuBarKey)
        set(checksUpdates, UpdateSettings.enabledKey)
        set(notifiesUpdates, UpdateSettings.notifyKey)
        set(anisetteServer, AppleIDSettings.anisetteKey)
        if let id = defaultCertificateID, let mapped = certificateIDs[id] {
            defaults.set(mapped.uuidString, forKey: Self.defaultCertificateKey)
        }
        if let languages { defaults.set(languages, forKey: Self.languagesKey) }
    }

    /// How many settings the backup carries, for the restore summary.
    var count: Int {
        [autoRefreshEnabled as Any?, autoRefreshDaysBefore, showsMenuBarExtra, checksUpdates,
         notifiesUpdates, anisetteServer, defaultCertificateID, languages].compactMap { $0 }.count
    }
}

/// How a backup is merged into what is already on this Mac. Pure functions,
/// so the rules can be checked without touching real data.
enum BackupMerge {
    /// Source URLs not yet present, compared without a trailing slash and
    /// case-insensitively, in the backup's order.
    static func newSourceURLs(backup: [String], existing: [String]) -> [String] {
        func key(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }
        var seen = Set(existing.map(key))
        return backup.filter { seen.insert(key($0)).inserted }
    }

    /// Maps backup certificate ids to local ones by content hash.
    static func certificateMatches(backup: [BackupCertificate], localHashes: [UUID: String]) -> [UUID: UUID] {
        var byHash: [String: UUID] = [:]
        for (id, hash) in localHashes { byHash[hash] = id }
        var map: [UUID: UUID] = [:]
        for cert in backup {
            if let local = byHash[cert.contentHash] { map[cert.certificate.id] = local }
        }
        return map
    }

    /// The same app as `LibraryApp` replacement uses: equal bundle id, and
    /// equal platform when both are known (iOS and tvOS builds can share one).
    static func isSameApp(_ a: LibraryApp, _ b: LibraryApp) -> Bool {
        a.bundleIdentifier == b.bundleIdentifier
            && (a.platform == nil || b.platform == nil || a.platform == b.platform)
    }

    /// Splits backup Library apps into ones already present (mapped to the
    /// local id) and ones to add. Added apps keep their id unless it is taken.
    static func libraryPlan(backup: [BackupLibraryApp], existing: [LibraryApp])
        -> (idMap: [UUID: UUID], toAdd: [BackupLibraryApp]) {
        var map: [UUID: UUID] = [:]
        var toAdd: [BackupLibraryApp] = []
        var taken = Set(existing.map(\.id))
        for item in backup {
            if let local = existing.first(where: { isSameApp($0, item.app) })
                ?? toAdd.first(where: { isSameApp($0.app, item.app) })?.app {
                map[item.app.id] = local.id
                continue
            }
            var copy = item
            if taken.contains(copy.app.id) {
                copy.app = copy.app.withID(UUID())
            }
            taken.insert(copy.app.id)
            map[item.app.id] = copy.app.id
            toAdd.append(copy)
        }
        return (map, toAdd)
    }

    /// Install records not yet present (same app on the same device), with
    /// their Library and certificate references moved to local ids.
    static func newInstallRecords(backup: [InstallRecord], existing: [InstallRecord],
                                  libraryIDs: [UUID: UUID], certificateIDs: [UUID: UUID]) -> [InstallRecord] {
        var seen = Set(existing.map { "\($0.bundleIdentifier)\u{0}\($0.deviceUDID)" })
        var taken = Set(existing.map(\.id))
        var result: [InstallRecord] = []
        for record in backup where seen.insert("\(record.bundleIdentifier)\u{0}\(record.deviceUDID)").inserted {
            var copy = record
            if taken.contains(copy.id) { copy.id = UUID() }
            taken.insert(copy.id)
            copy.libraryAppID = libraryIDs[record.libraryAppID] ?? record.libraryAppID
            // A path on the other Mac; the Library's file is used here.
            copy.keptIPAURL = nil
            copy.certificateID = record.certificateID.map { certificateIDs[$0] ?? $0 }
            result.append(copy)
        }
        return result
    }
}

extension LibraryApp {
    func withID(_ id: UUID) -> LibraryApp {
        var copy = self
        copy.id = id
        return copy
    }
}
