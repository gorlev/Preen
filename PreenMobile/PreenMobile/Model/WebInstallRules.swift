// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// An app iOS fetched from Preen without Wi-Fi. iOS does not say how that
/// ended, so what was known before is kept until this phone can be read.
struct WebInstall: Codable, Equatable, Sendable {
    /// What was noted about it.
    var record: InstallRecord
    var origin: AppOrigin
    /// What was noted before; nil for a new app.
    var previous: InstallRecord?
    var previousOrigin: AppOrigin?
    /// The version this phone is going to list, and the one it listed before.
    var version: String
    var replacedVersion: String?
}

/// Installing through iOS's own web install (`itms-services`), as plain
/// functions.
enum WebInstallRules {
    /// iOS takes the manifest only from an https address, so a small service
    /// of ours returns it. It keeps nothing.
    static let service = "https://install.getpreen.app/manifest"

    // MARK: When

    /// Whether iOS may fetch an app signed this way. Apple lets no free account
    /// do it, and Preen has to replace itself another way.
    static func isAllowed(signer: SigningChoice, teamID: String?, account: PhoneTransfer.Account?, isPreen: Bool) -> Bool {
        if isPreen { return false }
        if case .certificate = signer { return true }
        return account?.teams.first { $0.id == teamID }?.isFree == false
    }

    // MARK: Addresses

    /// The address of the manifest for the app at `package`. Throws when the
    /// service would not accept the app's id or version.
    static func manifest(bundleIdentifier: String, version: String, name: String, package: URL) throws -> URL {
        try check(bundleIdentifier: bundleIdentifier, version: version)
        let query = [("bundle", bundleIdentifier), ("version", version), ("name", title(name, or: bundleIdentifier)),
                     ("url", package.absoluteString)]
            .map { "\($0)=\(encoded($1))" }.joined(separator: "&")
        guard let url = URL(string: "\(service)?\(query)") else { throw PhoneProblem(.webInstallFailed, details: query) }
        return url
    }

    static func link(to manifest: URL) -> URL? {
        URL(string: "itms-services://?action=download-manifest&url=\(encoded(manifest.absoluteString))")
    }

    static func check(bundleIdentifier: String, version: String) throws {
        guard fits(bundleIdentifier, 155, also: ".-"), fits(version, 64, also: ".+_-") else {
            throw PhoneProblem(.webInstallNotPossible, details: "\(bundleIdentifier) \(version)")
        }
    }

    private static func fits(_ text: String, _ limit: Int, also others: String) -> Bool {
        (1...limit).contains(text.utf8.count) && text.utf8.allSatisfy { isPlain($0) || others.utf8.contains($0) }
    }

    /// At most 100 code points, without characters that XML does not allow.
    static func title(_ name: String, or other: String) -> String {
        let allowed = name.unicodeScalars.filter { $0.properties.generalCategory != .control && ![0xFFFE, 0xFFFF].contains($0.value) }
        var title = ""
        var count = 0
        // By whole characters, so that no emoji is cut in two.
        for character in String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: .whitespacesAndNewlines) {
            count += character.unicodeScalars.count
            if count > 100 { break }
            title.append(character)
        }
        return title.isEmpty ? String(other.prefix(100)) : title
    }

    /// Also encodes "+", which `URLComponents` leaves for the server to read as
    /// a space.
    static func encoded(_ text: String) -> String {
        text.utf8.map { isPlain($0) || "-._~".utf8.contains($0) ? String(UnicodeScalar($0)) : String(format: "%%%02X", $0) }.joined()
    }

    private static func isPlain(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"): true
        default: false
        }
    }

    /// Whether the service's answer makes iOS fetch this app from `package`.
    static func isManifest(_ data: Data, for bundleIdentifier: String, at package: URL) -> Bool {
        struct Manifest: Decodable {
            struct Item: Decodable {
                struct Asset: Decodable { var kind: String, url: String }
                struct Metadata: Decodable {
                    var id: String
                    enum CodingKeys: String, CodingKey { case id = "bundle-identifier" }
                }
                var assets: [Asset]
                var metadata: Metadata
            }
            var items: [Item]
        }
        guard let items = try? PropertyListDecoder().decode(Manifest.self, from: data).items, items.count == 1 else { return false }
        return items[0].metadata.id == bundleIdentifier
            && items[0].assets.filter { $0.kind == "software-package" }.map(\.url) == [package.absoluteString]
    }

    // MARK: Afterwards

    enum Verdict: Equatable { case installed, waiting, failed }

    /// iOS may take this long to put the app in place.
    static let installTime: TimeInterval = 600

    /// What this phone's own list says about it. A list without Preen itself
    /// is incomplete and proves no failure.
    static func verdict(on install: WebInstall, installed: [DeviceApp], profiles: [InstalledProfile],
                        ownBundleIdentifier: String, now: Date) -> Verdict {
        let record = install.record
        if let app = installed.first(where: { $0.bundleIdentifier == record.bundleIdentifier }), app.version == install.version,
           app.applicationIdentifier == nil || app.applicationIdentifier == record.applicationIdentifier {
            guard install.version == install.replacedVersion, let expected = record.expiresAt else { return .installed }
            // The same version as before: only its profile tells them apart.
            let expiry = RenewalRules.expiry(of: record.applicationIdentifier, in: profiles)
            if let expiry, expiry >= expected.addingTimeInterval(-60) { return .installed }
        }
        let isComplete = installed.contains { $0.bundleIdentifier == ownBundleIdentifier }
        let age = now.timeIntervalSince(record.installedAt)
        return !isComplete || (0..<installTime).contains(age) ? .waiting : .failed
    }

    /// Confirms what this phone lists and puts back what was noted before for
    /// the rest. Returns the bundle ids of the confirmed ones.
    static func settle(_ state: inout LocalState, installed: [DeviceApp], profiles: [InstalledProfile],
                       ownBundleIdentifier: String, now: Date) -> Set<String> {
        var (confirmed, waiting): (Set<String>, [WebInstall]) = ([], [])
        for install in state.webInstalls ?? [] {
            let id = install.record.bundleIdentifier
            // Another install of the app was noted since, such as one from the
            // Mac. The dates went through a file, which keeps whole seconds.
            guard let index = state.records.firstIndex(where: { $0.bundleIdentifier == id }),
                  abs(state.records[index].installedAt.timeIntervalSince(install.record.installedAt)) < 1 else { continue }
            switch verdict(on: install, installed: installed, profiles: profiles, ownBundleIdentifier: ownBundleIdentifier, now: now) {
            case .waiting: waiting.append(install)
            case .installed: confirmed.insert(id)
            case .failed:
                let listed = installed.first { $0.bundleIdentifier == id }
                if install.previous == nil, let listed {
                    // Something is there all the same, from an earlier try.
                    state.records[index].installedVersion = listed.version
                    confirmed.insert(id)
                } else {
                    putBack(install, at: index, in: &state)
                }
            }
        }
        state.webInstalls = waiting.isEmpty ? nil : waiting
        return confirmed
    }

    private static func putBack(_ install: WebInstall, at index: Int, in state: inout LocalState) {
        let current = state.records.remove(at: index)
        let id = current.bundleIdentifier
        let origin = state.origins?.first { $0.installedBundleIdentifier == id }
        state.origins?.removeAll { $0.installedBundleIdentifier == id }
        guard var previous = install.previous else { return }
        // A Mac may have given the record its own id.
        previous.id = current.id
        state.records.insert(previous, at: index)
        guard var old = install.previousOrigin else { return }
        if let origin {
            // What the user chose about updates since stays.
            (old.skippedVersion, old.ignoresUpdates, old.choiceChangedAt) = (origin.skippedVersion, origin.ignoresUpdates, origin.choiceChangedAt)
        }
        state.origins = (state.origins ?? []) + [old]
    }
}
