// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What is remembered about the sources (`sources.json`).
struct SourceList: Codable, Equatable, Sendable {
    static let fileName = "sources.json"
    private static let announcedLimit = 500

    private(set) var addresses: [URL] = []
    /// Removed by the user, so the Mac's list does not bring them back.
    private(set) var removed: [URL] = []
    /// When each source was last read from its address.
    var loadedAt: [String: Date] = [:]
    /// The last check for updates that reached a source.
    var checkedAt: Date?
    /// Versions a notification was shown for, oldest first.
    private(set) var announced: [String] = []
    /// Sources whose new versions come without a notification. Optional,
    /// because older files do not have it.
    private(set) var muted: [URL]?
    /// What the builds behind download addresses are for, by bundle id. Only
    /// for those that were asked. Optional like `muted`.
    private(set) var platforms: [String: [String: AppPlatform]]?

    func contains(_ url: URL) -> Bool { addresses.contains { SourceAddress.isSame($0, url) } }

    mutating func add(_ url: URL) {
        removed.removeAll { SourceAddress.isSame($0, url) }
        if !contains(url) { addresses.append(url) }
    }

    mutating func remove(_ url: URL) {
        addresses.removeAll { SourceAddress.isSame($0, url) }
        loadedAt[url.absoluteString] = nil
        mute(url, false)
        if !removed.contains(where: { SourceAddress.isSame($0, url) }) { removed.append(url) }
    }

    func isMuted(_ url: URL) -> Bool { muted?.contains { SourceAddress.isSame($0, url) } ?? false }

    mutating func mute(_ url: URL, _ isOn: Bool) {
        guard isMuted(url) != isOn else { return }
        muted = (muted ?? []).filter { !SourceAddress.isSame($0, url) } + (isOn ? [url] : [])
    }

    /// Keeps of an app's other builds only those at the `listed` addresses.
    mutating func note(_ platform: AppPlatform, for link: URL, of bundleIdentifier: String, listed: Set<String>) {
        var known = (platforms?[bundleIdentifier] ?? [:]).filter { listed.contains($0.key) }
        known[link.absoluteString] = platform
        platforms = (platforms ?? [:]).merging([bundleIdentifier: known]) { $1 }
    }

    /// Puts these first, in this order. Later additions go to the end.
    mutating func order(_ urls: [URL]) {
        let first = urls.filter(addresses.contains)
        addresses = first + addresses.filter { !first.contains($0) }
    }

    mutating func merge(_ urls: [URL]) {
        for url in urls.compactMap({ SourceAddress.parse($0.absoluteString) })
        where !contains(url) && !removed.contains(where: { SourceAddress.isSame($0, url) }) {
            addresses.append(url)
        }
    }

    /// The addresses not read for `age` seconds.
    func addresses(olderThan age: TimeInterval, at now: Date) -> [URL] {
        addresses.filter { url in
            guard let date = loadedAt[url.absoluteString] else { return true }
            // A date in the future comes from a clock that was wrong.
            return date > now || now.timeIntervalSince(date) >= age
        }
    }

    mutating func markAnnounced(_ keys: [String]) {
        announced = Array((announced + keys.filter { !announced.contains($0) }).suffix(Self.announcedLimit))
    }

    mutating func unmarkAnnounced(_ keys: [String]) { announced.removeAll(where: keys.contains) }
}

enum SourceAddress {
    /// The address in a pasted text, or nil. iOS loads nothing over plain
    /// http, so https takes its place.
    static func parse(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace),
              var parts = URLComponents(string: text.contains("://") ? text : "https://" + text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        if scheme == "http", parts.port == 80 { parts.port = nil }
        parts.scheme = "https"
        parts.fragment = nil
        return parts.url
    }

    /// Case in the host, a slash at the end and the scheme make no difference.
    static func isSame(_ a: URL, _ b: URL) -> Bool { key(a) == key(b) }

    private static func key(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url.absoluteString }
        parts.scheme = nil
        parts.host = parts.host?.lowercased()
        if parts.port == 443 || parts.port == 80 { parts.port = nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string ?? url.absoluteString
    }
}

enum SourceAddressError: LocalizedError, Equatable {
    case invalid
    case duplicate

    var errorDescription: String? {
        switch self {
        case .invalid: String(localized: "Bu bir kaynak adresi değil. Adres “ornek.com/apps.json” gibi görünür.")
        case .duplicate: String(localized: "Bu kaynak listede zaten var.")
        }
    }
}
