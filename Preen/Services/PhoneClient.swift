// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

/// The rules for Preen on the iPhone and iPad as plain functions: which phones can have
/// it, what the Mac sends, and how renewals made on the phone change the
/// Mac's records.
enum PhoneClient {
    static let minimumOSVersion = "17.4"

    /// iPhones and iPads. A version that is not known yet does not count.
    static func supports(_ device: Device) -> Bool {
        device.kind != .appletv && !SystemVersion.isLower(device.osVersion, than: minimumOSVersion)
    }

    /// The install of Preen itself on a phone.
    static func client(on udid: String, in records: [InstallRecord]) -> InstallRecord? {
        records
            .filter {
                $0.deviceUDID == udid && $0.deviceKind != .appletv
                    && InstallHistory.isSameBundle($0.bundleIdentifier, as: PhoneTransfer.phoneBundleIdentifier)
            }
            .max { $0.installedAt < $1.installedAt }
    }

    enum Offer: Equatable, Sendable {
        case update, reinstall
        /// The phone has updated itself past this Mac's copy, so the
        /// published one is installed again, never the older one.
        case reinstallPublished
    }

    /// `isSameFile` says whether the bundled app is the one installed last,
    /// nil when that is not known. An older app is never offered.
    static func offer(bundled: String, installed: String?, isSameFile: Bool?) -> Offer {
        guard let installed else { return isSameFile == false ? .update : .reinstall }
        if AppModel.isNewer(bundled, than: installed) { return .update }
        if AppModel.isNewer(installed, than: bundled) { return .reinstallPublished }
        return isSameFile == false ? .update : .reinstall
    }

    static func transfer(for device: Device, records: [InstallRecord], account: PhoneTransfer.Account?,
                         origins: [AppOrigin]? = nil, sources: [URL]? = nil, macID: UUID? = nil,
                         phoneApp: PhoneAppRelease? = nil, at date: Date = Date()) -> PhoneTransfer {
        PhoneTransfer(createdAt: date, deviceUDID: device.udid, deviceName: device.name, account: account,
                      records: records.filter { $0.deviceUDID == device.udid },
                      origins: origins, sources: sources, macID: macID, phoneApp: phoneApp)
    }

    /// Where the apps on one phone came from, going by their Library entries.
    static func origins(of records: [InstallRecord], on udid: String, library: [LibraryApp],
                        sources: [Source]) -> [AppOrigin] {
        records.filter { $0.deviceUDID == udid }.compactMap { record in
            guard let app = library.first(where: { $0.id == record.libraryAppID }) else { return nil }
            // Sources can share a name; the one that lists the app is meant.
            let named = sources.filter { $0.name == app.sourceName }
            let listing = named.first { $0.apps.contains { $0.bundleIdentifier == app.bundleIdentifier } }
            let entry = (listing.map { [$0] } ?? sources).lazy
                .compactMap { $0.apps.first { $0.bundleIdentifier == app.bundleIdentifier } }.first
            return AppOrigin(installedBundleIdentifier: record.bundleIdentifier,
                             bundleIdentifier: app.bundleIdentifier,
                             sourceURL: (listing ?? named.first)?.sourceURL,
                             iconURL: app.iconURL ?? entry?.iconURL,
                             skippedVersion: app.skippedVersion, ignoresUpdates: app.ignoresUpdates,
                             name: app.downloadURL == nil ? nil : app.name,
                             choiceChangedAt: app.updateChoiceChangedAt)
        }
    }

    /// The Library after the choices about updates made on a phone. One that
    /// was made here since stays.
    static func applying(_ choices: [UpdateChoice], to library: [LibraryApp], records: [InstallRecord],
                         on udid: String) -> [LibraryApp] {
        var library = library
        for choice in choices.sorted(by: { $0.changedAt < $1.changedAt }) {
            guard let record = records.first(where: {
                $0.deviceUDID == udid && $0.bundleIdentifier == choice.installedBundleIdentifier
            }), let index = library.firstIndex(where: { $0.id == record.libraryAppID }),
                  choice.changedAt > library[index].updateChoiceChangedAt ?? .distantPast else { continue }
            library[index].skippedVersion = choice.skippedVersion
            library[index].ignoresUpdates = choice.ignoresUpdates ? true : nil
            library[index].updateChoiceChangedAt = choice.changedAt
        }
        return library
    }

    /// Brings records up to date with what the phone did. Installs come first,
    /// then removals, then renewals. Unknown installs, and changes older than
    /// the Mac's own, change nothing. `sentAt` is when the phone last got the
    /// Mac's records: an install made here after that is newer than a removal
    /// there, or the device's own list decides.
    static func merging(_ state: PhoneState, into records: [InstallRecord], on udid: String,
                        sentAt: Date? = nil) -> [InstallRecord] {
        let installs = state.installs ?? []
        let installed = Set(installs.map(\.bundleIdentifier))
        let removed = Set(state.removed ?? []).subtracting(installed)
        return records.compactMap { record in
            guard record.deviceUDID == udid else { return record }
            if removed.contains(record.bundleIdentifier), let sentAt, record.installedAt <= sentAt { return nil }
            var record = record
            let install = installs
                .filter { $0.bundleIdentifier == record.bundleIdentifier && $0.installedAt > record.installedAt }
                .max { $0.installedAt < $1.installedAt }
            if let install { record = record.adopting(install) }
            return renewing(record, with: state.renewals)
        }
    }

    private static func renewing(_ record: InstallRecord, with renewals: [PhoneState.Renewal]) -> InstallRecord {
        guard let expiry = record.expiresAt else { return record }
        let newest = renewals
            .filter { $0.recordID == record.id && $0.bundleIdentifier == record.bundleIdentifier }
            .filter { $0.expiresAt > expiry && $0.renewedAt > record.installedAt }
            .max { $0.expiresAt < $1.expiresAt }
        guard let newest else { return record }
        var copy = record
        copy.expiresAt = newest.expiresAt
        copy.installedAt = newest.renewedAt
        copy.refreshProblem = nil
        return copy
    }

    /// What was last sent to a phone, to tell whether it has to be sent again.
    struct SyncMark: Codable, Equatable, Sendable {
        var records: String
        var account: String?
        /// The Mac was signed in to Apple then, so there was a session to send.
        var wasSignedIn: Bool
        var date: Date
        /// The sources and origins. Nil in marks of versions that did not
        /// send them.
        var sources: String?
        /// The phone app this Mac had then.
        var phoneApp: PhoneAppRelease?
        /// The certificates that went with it.
        var certificateRequest: UUID?

        init(records: [InstallRecord], on udid: String, account: PhoneTransfer.Account?, isSignedIn: Bool,
             origins: [AppOrigin] = [], sources: [URL] = [], phoneApp: PhoneAppRelease? = nil, date: Date = Date()) {
            self.records = Self.fingerprint(records, on: udid)
            self.sources = Self.fingerprint(origins, sources)
            self.account = account.map(Self.name)
            wasSignedIn = isSignedIn
            self.phoneApp = phoneApp
            self.date = date
        }

        /// Signing out on the Mac is no reason to send anything: the phone
        /// keeps its own session.
        func isCurrent(records: [InstallRecord], on udid: String, account: PhoneTransfer.Account?,
                       isSignedIn: Bool, origins: [AppOrigin] = [], sources: [URL] = [],
                       phoneApp: PhoneAppRelease? = nil) -> Bool {
            // Nil while the bundled app has not been read, or there is none.
            if let phoneApp, phoneApp != self.phoneApp { return false }
            guard self.records == Self.fingerprint(records, on: udid),
                  self.sources == Self.fingerprint(origins, sources) else { return false }
            guard let account else { return true }
            return self.account == Self.name(account) && (wasSignedIn || !isSignedIn)
        }

        private static func name(_ account: PhoneTransfer.Account) -> String {
            "\(account.email) \(account.teamID)"
        }

        /// Leaves out what only concerns the Mac.
        private static func fingerprint(_ records: [InstallRecord], on udid: String) -> String {
            let relevant = records.filter { $0.deviceUDID == udid }
                .map { record -> InstallRecord in
                    var copy = record
                    copy.refreshProblem = nil
                    copy.keptIPAURL = nil
                    // Follows from the file, whose path is in the options.
                    copy.options.iconID = nil
                    return copy
                }
                .sorted { $0.id.uuidString < $1.id.uuidString }
            return hash(relevant)
        }

        /// The order says nothing the phone needs.
        private static func fingerprint(_ origins: [AppOrigin], _ sources: [URL]) -> String {
            hash(origins.sorted { $0.installedBundleIdentifier < $1.installedBundleIdentifier })
                + hash(Set(sources.map(\.absoluteString)).sorted())
        }

        private static func hash<T: Encodable>(_ value: T) -> String {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = .sortedKeys
            let data = (try? encoder.encode(value)) ?? Data()
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Certificates the user wants on a phone. They go with every transfer
    /// until the phone says it has them: a later transfer replaces one that
    /// Preen on the phone was not opened for.
    struct CertificateRequest: Codable, Equatable, Sendable {
        var id = UUID()
        var certificates: [SigningCertificate.ID]
    }

    /// Whether Preen on this phone could sign with a certificate and its
    /// profile. The phone checks again, with the same rules.
    static func canUse(_ profile: ProvisionInfo, on udid: String, at date: Date = Date()) -> Bool {
        guard profile.applicationIdentifier != nil, let expiry = profile.expirationDate, expiry > date,
              profile.platforms.isEmpty || profile.platforms.contains(where: { $0.lowercased() == "ios" }) else { return false }
        return profile.provisionsAllDevices || profile.lists(device: udid)
    }

    /// What the device page shows about one phone.
    struct SyncStatus: Equatable, Sendable {
        var mark: SyncMark?
        /// The phone app has written its state, so it was opened.
        var hasAnswered = false
        var isRunning = false
        var problem: String?
        /// When the phone was last asked.
        var checkedAt: Date?
        /// Not on the phone yet.
        var certificates: CertificateRequest?
        /// What the phone took over last.
        var sentCertificates: [SigningCertificate.ID] = []

        var hasUnsentCertificates: Bool { certificates != nil && mark?.certificateRequest != certificates?.id }

        /// Whether `state` says that the certificates have arrived.
        mutating func confirmCertificates(_ state: PhoneState) -> Bool {
            guard let request = certificates, state.certificateRequest == request.id else { return false }
            (certificates, sentCertificates) = (nil, request.certificates)
            return true
        }
    }

    /// The part of `SyncStatus` that is kept between launches.
    private struct Stored: Codable {
        var mark: SyncMark?
        var hasAnswered: Bool
        var certificates: CertificateRequest?
        var sentCertificates: [SigningCertificate.ID]?
    }

    private static let storageKey = "preen.phoneSync"
    private static let macIDKey = "preen.phoneSync.macID"

    /// A random id of this Mac, made the first time it is needed.
    static func macID() -> UUID {
        if let known = UserDefaults.standard.string(forKey: macIDKey).flatMap(UUID.init(uuidString:)) { return known }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: macIDKey)
        return id
    }

    static func loadStatus() -> [String: SyncStatus] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let stored = try? JSONDecoder().decode([String: Stored].self, from: data) else { return [:] }
        return stored.mapValues {
            SyncStatus(mark: $0.mark, hasAnswered: $0.hasAnswered, certificates: $0.certificates,
                       sentCertificates: $0.sentCertificates ?? [])
        }
    }

    static func saveStatus(_ status: [String: SyncStatus]) {
        let stored = status.mapValues {
            Stored(mark: $0.mark, hasAnswered: $0.hasAnswered, certificates: $0.certificates,
                   sentCertificates: $0.sentCertificates)
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
