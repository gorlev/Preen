// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One app installed on one device by Preen, remembered so it can be signed
/// and installed again before its signature runs out.
struct InstallRecord: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    /// The Library entry whose .ipa was installed.
    var libraryAppID: UUID
    var appName: String
    /// The bundle id on the device (after any override).
    var bundleIdentifier: String
    var deviceUDID: String
    var deviceName: String
    var deviceKind: Device.Kind
    var installedAt: Date
    /// When the signature stops working: the expiry of the certificate or of
    /// one of the profiles used, whichever comes first. Nil when it does not run out (ad hoc,
    /// or an IPA installed with its own signature).
    var expiresAt: Date?
    var certificateID: UUID?
    var certificateName: String?
    var mode: SigningMode
    /// The options used, so a refresh produces the same app.
    var options: SigningOptions
    var autoRefresh: Bool
    /// Why the last automatic refresh could not run, for the Library pane.
    var refreshProblem: String?
    /// The app version on the device. Nil in records of earlier Preen versions.
    var installedVersion: String?
    /// The system version of the device when it was last seen.
    var deviceOSVersion: String?
    /// The .ipa this install renews from when the Library has moved on to a
    /// version the device cannot run.
    var keptIPAURL: URL?
    /// The `application-identifier` this install was signed with. Nil in
    /// records of earlier Preen versions.
    var applicationIdentifier: String?
    /// Set when an Apple ID install uses the App ID of the copy it replaced
    /// (see `InPlaceUpdate`); renewals have to use the same.
    var inPlaceAppID: String?
    /// Serial of the certificate this install was signed with. A new Apple ID
    /// profile alone renews it only while that certificate is in the profile.
    /// An install the phone made with a certificate of its own has a serial,
    /// but no `certificateID`. Nil in records of earlier Preen versions.
    var certificateSerial: String?
    /// Set on installs made on the phone, whose options are what the user chose
    /// there. Earlier phone apps could not change them and do not set it.
    var optionsSetOnPhone: Bool?
    /// What Apple had to allow for this install, with the extensions that have
    /// a profile of their own; a renewal needs all of these profiles. Nil for
    /// most apps and in records of earlier Preen versions.
    var capabilities: [BundleCapabilities]?
    /// The `application-identifier` of each extension that was signed with an
    /// extra profile of the certificate, by bundle id. Nil when the main
    /// profile signed everything.
    var extensionIdentifiers: [String: String]?

    var isExpired: Bool { expiresAt.map { $0 < Date() } ?? false }

    /// Certificate and Apple ID installs run out and can be renewed.
    var canRefresh: Bool { (mode == .certificate || mode == .appleID) && expiresAt != nil }
}

extension Device.Kind: Codable {}

/// Persists install records as JSON next to the library.
struct InstallRecordStore: Sendable {
    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preen", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("installs.json")
    }

    func load() -> [InstallRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([InstallRecord].self, from: data)) ?? []
    }

    func save(_ records: [InstallRecord]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
