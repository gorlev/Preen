// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How install records and Library apps stay connected: which app a record
/// belongs to, what happens to it when the app's file is replaced, and which
/// choices of the last install the next one starts with.
enum InstallHistory {
    /// Whether an app with `installed` as its bundle id on a device is `base`:
    /// under its own id, or with the team id that Apple ID signing appends.
    static func isSameBundle(_ installed: String, as base: String) -> Bool {
        UpdateRules.isSameBundle(installed, as: base)
    }

    static func matches(_ record: InstallRecord, _ app: LibraryApp) -> Bool {
        (isSameBundle(record.bundleIdentifier, as: app.bundleIdentifier) || AppCopies.isCopy(record.bundleIdentifier, of: app.bundleIdentifier))
            && (app.platform?.supports(record.deviceKind) ?? true)
    }

    /// Connects records whose Library entry is gone to the entry of the same
    /// app, so they can be renewed again.
    static func relinking(_ records: [InstallRecord], to library: [LibraryApp]) -> [InstallRecord] {
        let known = Set(library.map(\.id))
        return records.map { record in
            guard !known.contains(record.libraryAppID),
                  let app = library.first(where: { matches(record, $0) }) else { return record }
            var copy = record
            copy.libraryAppID = app.id
            return copy
        }
    }

    struct Replacement {
        var library: [LibraryApp]
        var records: [InstallRecord]
        /// The new entry as it was stored.
        var entry: LibraryApp
        /// Files nothing refers to any more.
        var filesToDelete: [URL]
    }

    /// Puts `app` at the top of the library in place of older entries for the
    /// same app. The entry keeps its id, so its install records, the selection
    /// and the user's update choices stay with it.
    ///
    /// A device that cannot run the new version, or has a later one, keeps
    /// renewing from the file it was installed from.
    static func replacing(with app: LibraryApp, in library: [LibraryApp],
                          records: [InstallRecord]) -> Replacement {
        let replaced = library.filter { BackupMerge.isSameApp($0, app) }
        var entry = app
        if let old = replaced.first(where: { old in records.contains { $0.libraryAppID == old.id } }) ?? replaced.first {
            entry.id = old.id
            entry.ignoresUpdates = old.ignoresUpdates
            entry.skippedVersion = old.skippedVersion
            if old.version == app.version && app.state == .downloaded {
                entry.state = old.state
                entry.signedWithCertificate = old.signedWithCertificate
            }
        }

        let others = library.filter { !BackupMerge.isSameApp($0, app) }
        let newLibrary = [entry] + others
        let replacedIDs = Set(replaced.map(\.id))
        let newRecords = relinking(records, to: replaced + others + [entry]).map { record -> InstallRecord in
            guard replacedIDs.contains(record.libraryAppID) || record.libraryAppID == entry.id else { return record }
            let old = replaced.first { $0.id == record.libraryAppID }
            // Records of earlier Preen versions do not name their version.
            var copy = record
            if copy.installedVersion == nil { copy.installedVersion = old?.version }
            copy.libraryAppID = entry.id
            if accepts(entry, copy, insteadOf: old) {
                copy.keptIPAURL = nil
            } else if record.keptIPAURL == nil, let old,
                      !UpdateRules.isDowngrade(to: old.version, from: copy.installedVersion ?? old.version) {
                // A phone may have moved on to a version this file is older than.
                copy.keptIPAURL = old.localIPAURL
            }
            return copy
        }
        let candidates = replaced.compactMap(\.localIPAURL) + records.compactMap(\.keptIPAURL)
        return Replacement(library: newLibrary, records: newRecords, entry: entry,
                           filesToDelete: unused(candidates, library: newLibrary, records: newRecords))
    }

    /// The files among `candidates` that no entry and no record uses.
    static func unused(_ candidates: [URL], library: [LibraryApp], records: [InstallRecord]) -> [URL] {
        let used = Set((library.compactMap(\.localIPAURL) + records.compactMap(\.keptIPAURL)).map(\.standardizedFileURL))
        return Array(Set(candidates.map(\.standardizedFileURL)).subtracting(used))
    }

    /// Whether a renewal of `record` may install the app's current file. While
    /// the device's system is unknown, a file that may need a newer one than
    /// `old` did is not accepted: the old file cannot be downloaded again.
    static func accepts(_ app: LibraryApp, _ record: InstallRecord, insteadOf old: LibraryApp? = nil) -> Bool {
        guard record.canRefresh else { return true }
        if let installed = record.installedVersion, AppModel.isNewer(installed, than: app.version) { return false }
        if record.options.supportOlderOS { return true }
        if record.deviceOSVersion == nil, let old, let minimum = app.minOSVersion, app.version != old.version {
            return old.minOSVersion.map { !SystemVersion.isLower($0, than: minimum) } ?? false
        }
        return SystemVersion.isSupported(minimum: app.minOSVersion, on: record.deviceOSVersion)
    }

    /// Notes the system version of each device. After a system update a device
    /// may run the Library's version, and then needs no file of its own.
    static func updatingSystems(of devices: [Device], in records: [InstallRecord],
                                library: [LibraryApp]) -> [InstallRecord] {
        records.map { record in
            guard let device = devices.first(where: { $0.udid == record.deviceUDID }), !device.osVersion.isEmpty,
                  device.osVersion != record.deviceOSVersion else { return record }
            var copy = record
            copy.deviceOSVersion = device.osVersion
            if copy.keptIPAURL != nil, let app = library.first(where: { $0.id == record.libraryAppID }),
               accepts(app, copy) { copy.keptIPAURL = nil }
            return copy
        }
    }

    /// Records of apps that are no longer on the device, going by the `apps` it
    /// listed at `date`. An empty list is not taken as proof, and installs
    /// newer than the list are left alone.
    static func missing(from apps: [DeviceApp], on udid: String, listedAt date: Date,
                        in records: [InstallRecord]) -> [InstallRecord] {
        guard !apps.isEmpty else { return [] }
        let present = Set(apps.map(\.bundleIdentifier))
        return records.filter {
            $0.deviceUDID == udid && $0.installedAt < date && !present.contains($0.bundleIdentifier)
        }
    }

    /// The options the next install of an app starts with. A custom version
    /// number belongs to the version it was written for.
    static func options(from record: InstallRecord?, installing version: String?) -> SigningOptions {
        guard let record, record.mode != .keepSignature else { return .none }
        var options = record.options
        if version == nil || record.installedVersion != version { options.bundleVersion = "" }
        return options
    }
}

/// Replacing an installed copy while its data stays. iOS allows that only when
/// both copies are signed with the same `application-identifier`: the team and
/// the App ID of the profile. The certificate itself does not matter.
///
/// When the copy's App ID belongs to the team of the signed-in Apple ID, Preen
/// can get a profile for that App ID and sign under it.
struct InPlaceUpdate: Hashable, Sendable {
    /// The bundle id of the copy on the device; it stays as it is.
    var bundleIdentifier: String
    /// The App ID without the team, for example "com.example.app". "*" when the
    /// copy was signed with a wildcard profile: the signer writes the profile's
    /// identifier into the app as it is, so the next copy has the same one.
    var appID: String

    init(bundleIdentifier: String, appID: String) {
        self.bundleIdentifier = bundleIdentifier
        self.appID = appID
    }

    /// Nil when the copy is signed by another team.
    init?(replacing app: DeviceApp, team: String?) {
        guard app.isSideloaded, let team, !team.isEmpty, let identifier = app.applicationIdentifier,
              identifier.hasPrefix(team + ".") else { return nil }
        let appID = String(identifier.dropFirst(team.count + 1))
        guard !appID.isEmpty else { return nil }
        self.init(bundleIdentifier: app.bundleIdentifier, appID: appID)
    }

    /// The one an Apple ID install used before.
    init?(repeating record: InstallRecord) {
        guard record.mode == .appleID, let appID = record.inPlaceAppID else { return nil }
        self.init(bundleIdentifier: record.bundleIdentifier, appID: appID)
    }

    /// The bundle id Apple ID signing gives an app: the team id is added.
    static func ownBundleIdentifier(for bundleIdentifier: String, team: String?) -> String {
        guard let team, !team.isEmpty, !bundleIdentifier.hasSuffix(".\(team)") else { return bundleIdentifier }
        return "\(bundleIdentifier).\(team)"
    }

    /// The copy among `apps` that Apple ID signing would otherwise put a second
    /// app next to. `record` is the last install of the app on that device; a
    /// bundle id the user chose (`isCustom`) is only looked for as it is.
    static func find(_ bundleIdentifier: String, isCustom: Bool = false, record: InstallRecord?,
                     in apps: [DeviceApp], team: String?) -> InPlaceUpdate? {
        let own = ownBundleIdentifier(for: bundleIdentifier, team: team)
        return [bundleIdentifier, isCustom ? nil : record?.bundleIdentifier].lazy
            .compactMap { id in apps.first { $0.bundleIdentifier == id && id != own } }
            .compactMap { InPlaceUpdate(replacing: $0, team: team) }
            .first
    }

    /// Whether this copy is the one to update. Only in question when the app is
    /// there a second time, as Apple ID signing installs it: then it is the one
    /// installed last.
    func isPreferred(for bundleIdentifier: String, record: InstallRecord?, in apps: [DeviceApp], team: String?) -> Bool {
        let own = Self.ownBundleIdentifier(for: bundleIdentifier, team: team)
        return !apps.contains { $0.bundleIdentifier == own } || record?.bundleIdentifier == self.bundleIdentifier
    }
}

extension AppModel {
    /// The `application-identifier` apps signed with this certificate get.
    func applicationIdentifier(of certificate: SigningCertificate) -> String? {
        guard let name = certificate.provisionFileName else { return nil }
        if let known = profileIdentifiers[name] { return known }
        let found = CertificateImporter.parseProvisionFile(at: certStore.fileURL(name))?.applicationIdentifier
        profileIdentifiers[name] = found
        return found
    }

    /// The serial of a certificate. For one imported by an earlier Preen
    /// version it comes from the profile, when that allows no other.
    func serial(of certificate: SigningCertificate) -> String? {
        if let serial = certificate.serialNumber { return serial }
        guard let name = certificate.provisionFileName,
              let allowed = CertificateImporter.parseProvisionFile(at: certStore.fileURL(name))?.developerCertificates,
              allowed.count == 1 else { return nil }
        return CertificateImporter.serial(ofCertificate: allowed[0])
    }

    /// The `application-identifier` a recorded install has, from the record or
    /// from the certificate it was signed with.
    func applicationIdentifier(of record: InstallRecord) -> String? {
        record.applicationIdentifier ?? (record.mode == .certificate
            ? certificates.first { $0.id == record.certificateID }.flatMap(applicationIdentifier(of:)) : nil)
    }

    /// The newest install of an app by Preen, on one device or on any. Finds
    /// copies under a custom bundle id through their Library entry, but leaves
    /// out a second copy that was installed next to the app.
    func lastInstall(of bundleIdentifier: String, on udid: String?) -> InstallRecord? {
        let entries = Set(library.filter { $0.bundleIdentifier == bundleIdentifier }.map(\.id))
        return installRecords
            .filter { udid == nil || $0.deviceUDID == udid }
            .filter { InstallHistory.isSameBundle($0.bundleIdentifier, as: bundleIdentifier)
                || entries.contains($0.libraryAppID) }
            .filter { !AppCopies.isCopy($0.bundleIdentifier, of: bundleIdentifier) }
            .max { $0.installedAt < $1.installedAt }
    }

    /// The file a renewal of `record` signs again.
    func ipaURL(for record: InstallRecord) -> URL? {
        let url = keptIPA(for: record) ?? library.first { $0.id == record.libraryAppID }?.localIPAURL
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The file kept for `record` alone, if it is still there.
    func keptIPA(for record: InstallRecord) -> URL? {
        record.keptIPAURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Deletes files among `candidates` that nothing uses any more.
    func deleteUnusedIPAs(_ candidates: [URL]) {
        for url in InstallHistory.unused(candidates, library: library, records: installRecords)
        where url != ipaInUse?.standardizedFileURL {
            Self.deleteIPAFiles(at: url)
        }
    }

    /// Repairs what earlier versions left behind: records that lost their
    /// Library entry, and options that point at files outside Preen's folder.
    func repairInstallRecords() async {
        guard persistsRecords else { return }
        let entries = Set(library.map(\.id))
        let linked = Set(installRecords.filter { entries.contains($0.libraryAppID) }.map(\.id))
        let relinked = InstallHistory.relinking(installRecords, to: library)
        if relinked != installRecords { installRecords = relinked }
        // Earlier versions did not record which version they installed; their
        // records that still have their entry were installed from it.
        for index in installRecords.indices where installRecords[index].installedVersion == nil {
            guard linked.contains(installRecords[index].id) else { continue }
            installRecords[index].installedVersion = library
                .first { $0.id == installRecords[index].libraryAppID }?.version
        }

        let store = SigningFileStore.standard
        let current = installRecords
        let kept = await Task.detached(priority: .utility) {
            var result: [InstallRecord.ID: SigningOptions] = [:]
            for record in current where record.options.files.contains(where: { !store.contains($0) }) {
                // A missing file stays as it is and is reported when signing.
                if let options = try? store.keeping(record.options) { result[record.id] = options }
            }
            return result
        }.value
        for index in installRecords.indices {
            if let options = kept[installRecords[index].id] { installRecords[index].options = options }
        }
        // A job that has begun may use copies its record does not name yet.
        if activeJobCount == 0 { store.prune(keeping: installRecords.map(\.options)) }
    }
}
