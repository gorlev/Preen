// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A further profile of a certificate, for app extensions that have an App ID
/// of their own. The app itself is always signed with the certificate's main
/// profile. Both apps compile this file.
struct ExtraProfile: Codable, Hashable, Identifiable, Sendable {
    /// Also names the stored file.
    var id = UUID()
    var name: String
    /// `<team>.<App ID>`, where the App ID may end in `*`.
    var applicationIdentifier: String
    var expiresAt: Date
    /// The devices it lists. Nil when it allows every device.
    var devices: [String]?

    var fileName: String { "\(id.uuidString).mobileprovision" }
    var appID: String { Self.appID(in: applicationIdentifier) }

    func isExpired(at now: Date = Date()) -> Bool { expiresAt <= now }

    /// Without a device (an .ipa saved to a file) any list will do.
    func isUsable(on udid: String?, at now: Date) -> Bool {
        guard !isExpired(at: now) else { return false }
        guard let udid, let devices else { return true }
        return ProvisionInfo.isListed(udid, in: devices)
    }

    private static func appID(in applicationIdentifier: String) -> String {
        applicationIdentifier.firstIndex(of: ".").map { String(applicationIdentifier[$0...].dropFirst()) } ?? applicationIdentifier
    }
}

extension ExtraProfile {
    /// Nil when the profile does not say what it is for or until when.
    init?(_ profile: ProvisionInfo) {
        guard let identifier = profile.applicationIdentifier, identifier.contains("."),
              let expiry = profile.expirationDate else { return nil }
        self.init(name: profile.name, applicationIdentifier: identifier, expiresAt: expiry,
                  devices: profile.provisionsAllDevices ? nil : profile.provisionedDevices)
    }
}

// MARK: - Choosing

extension ExtraProfile {
    enum Choice: Equatable {
        /// The certificate's main profile.
        case main
        case extra(ExtraProfile)
    }

    /// The profile made for an extension: the one for its exact App ID,
    /// otherwise the wildcard that says most. Nil when there is none; the
    /// extension is then signed like the app, with the main profile.
    static func choice(for bundleIdentifier: String, main: String?, extras: [ExtraProfile],
                       device udid: String?, at now: Date) -> Choice? {
        let best = extras.filter { $0.isUsable(on: udid, at: now) }
            .compactMap { extra in rank(extra.applicationIdentifier, for: bundleIdentifier).map { (rank: $0, extra: extra) } }
            .max { ($0.rank, $0.extra.expiresAt) < ($1.rank, $1.extra.expiresAt) }
        let own = main.flatMap { rank($0, for: bundleIdentifier) }
        if let best, best.rank > own ?? -1 { return .extra(best.extra) }
        return own == nil ? nil : .main
    }

    /// The extras to sign these extensions with, by bundle id. Extensions that
    /// get the main profile are not in it.
    static func chosen(for bundleIdentifiers: [String], main: String?, extras: [ExtraProfile],
                       device udid: String?, at now: Date) -> [String: ExtraProfile] {
        var result: [String: ExtraProfile] = [:]
        for id in bundleIdentifiers {
            if case .extra(let extra) = choice(for: id, main: main, extras: extras, device: udid, at: now) { result[id] = extra }
        }
        return result
    }

    /// How closely an App ID fits a bundle id; nil when it does not cover it.
    private static func rank(_ applicationIdentifier: String, for bundleIdentifier: String) -> Int? {
        let appID = appID(in: applicationIdentifier)
        if appID == bundleIdentifier { return .max }
        guard appID.hasSuffix("*") else { return nil }
        let prefix = appID.dropLast()
        return bundleIdentifier.hasPrefix(prefix) && bundleIdentifier.count > prefix.count ? prefix.count : nil
    }
}

extension [ExtraProfile] {
    /// With `new` in place of the one for the same App ID.
    func adding(_ new: ExtraProfile) -> [ExtraProfile] {
        filter { $0.applicationIdentifier != new.applicationIdentifier } + [new]
    }
}
