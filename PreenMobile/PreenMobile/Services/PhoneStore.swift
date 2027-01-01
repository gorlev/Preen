// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What Preen remembers on this phone (`phone.json`).
struct LocalState: Codable, Equatable, Sendable {
    var deviceUDID: String
    var deviceName: String
    var account: PhoneTransfer.Account?
    var records: [InstallRecord]
    /// When the expiry dates were last read from the phone.
    var checkedAt: Date?
    /// Nil until the user has answered the offer.
    var remindersEnabled: Bool?
    /// Where the apps came from; see `AppOrigin`.
    var origins: [AppOrigin]?
    /// The sources in the Mac's last transfer; `SourcesModel` merges them.
    var macSources: [URL]?
    /// The bundle ids each Mac last sent, by its id.
    var macRecords: [String: [String]]?
    /// Nil counts as on once notifications are allowed.
    var updateNotificationsEnabled: Bool?
    /// What the user last chose to sign an app with.
    var lastSigner: SigningChoice?
    /// The phone app in the Mac's Preen, as of its last transfer.
    var macRelease: PhoneAppRelease?
    /// The newest published version of Preen and when it was last looked up.
    var publishedVersion: String?
    var publishedCheckedAt: Date?
    /// The newest one this phone can install by itself.
    var publishedApp: SignedPhoneApp?
    /// Set while Preen replaces itself, for the start after it.
    var preenInstall: PreenInstall?
    /// Made without Wi-Fi and not seen on this phone yet.
    var webInstalls: [WebInstall]?
}

/// A new Preen that was handed to iOS.
struct PreenInstall: Codable, Equatable, Sendable {
    var release: PhoneAppRelease
    var startedAt: Date
    /// What to note about it once it runs.
    var record: InstallRecord
}

/// Preen's folder in Application Support. It holds private keys, so
/// everything is owner-only, unreadable until the first unlock after a
/// restart, and left out of backups.
struct PhoneStore: Sendable {
    let root: URL

    static let standard = PhoneStore(root: URL.applicationSupportDirectory.appending(path: "Preen", directoryHint: .isDirectory))

    var pairing: URL { root.appending(path: PhoneTransfer.pairingFileName) }
    var appleID: URL { root.appending(path: PhoneTransfer.appleIDFolderName, directoryHint: .isDirectory) }
    /// Same places as `PhoneTransfer.containerPath` and `PhoneState.containerPath`.
    var transfer: URL { root.appending(path: "Transfer", directoryHint: .isDirectory) }
    var phoneState: URL { root.appending(path: "phone-state.json") }
    private var localState: URL { root.appending(path: "phone.json") }

    private var files: FileManager { .default }

    func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }

    /// Creates the folder and repeats its protection, which the Mac may have
    /// created without.
    func prepare() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try protect(root)
    }

    // MARK: State

    func load() -> LocalState? {
        guard let data = try? Data(contentsOf: localState) else { return nil }
        return try? PhoneTransferCoding.decode(LocalState.self, from: data)
    }

    func save(_ state: LocalState) throws {
        try write(PhoneTransferCoding.encode(state), to: localState)
    }

    /// What the Mac reads back. A missing or unreadable file is an empty one.
    func loadPhoneState() -> PhoneState {
        guard let data = try? Data(contentsOf: phoneState) else { return PhoneState(renewals: []) }
        return (try? PhoneTransferCoding.decode(PhoneState.self, from: data)) ?? PhoneState(renewals: [])
    }

    func save(_ state: PhoneState) throws {
        try write(PhoneTransferCoding.encode(state), to: phoneState)
    }

    /// Changes a part of what the Mac reads back and keeps the rest. Throws
    /// when the file is there but locked, rather than replacing it.
    func updatePhoneState(_ change: (inout PhoneState) -> Void) throws {
        if exists(phoneState) { _ = try Data(contentsOf: phoneState) }
        var state = loadPhoneState()
        change(&state)
        try save(state)
    }

    func loadRenewals() -> [PhoneState.Renewal] { loadPhoneState().renewals }

    func save(_ renewals: [PhoneState.Renewal]) throws {
        try updatePhoneState { $0.renewals = renewals }
    }

    /// Notes a renewal for the Mac; the last one of each app counts.
    func add(_ renewal: PhoneState.Renewal) throws {
        try save(loadRenewals().filter { $0.bundleIdentifier != renewal.bundleIdentifier } + [renewal])
    }

    func removeEverything() throws {
        if exists(root) { try files.removeItem(at: root) }
    }

    // MARK: Files

    /// Moves a file or folder over `destination` and protects it.
    func replace(_ destination: URL, with source: URL) throws {
        try protect(source)
        if exists(destination) {
            _ = try files.replaceItemAt(destination, withItemAt: source)
        } else {
            try files.moveItem(at: source, to: destination)
        }
        try protect(destination)
    }

    func remove(_ url: URL) throws {
        if exists(url) { try files.removeItem(at: url) }
    }

    func write(_ data: Data, to url: URL) throws {
        try prepare()
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try protect(url)
    }

    private func protect(_ url: URL) throws {
        var items = [url]
        if let inside = files.enumerator(at: url, includingPropertiesForKeys: nil), url.hasDirectoryPath || isFolder(url) {
            items += inside.compactMap { $0 as? URL }
        }
        for item in items {
            try files.setAttributes([.posixPermissions: isFolder(item) ? 0o700 : 0o600,
                                     .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                    ofItemAtPath: item.path)
        }
    }

    private func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return files.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }
}
