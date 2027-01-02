// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A second copy of an app next to the first, for another account. Its bundle
/// id says so, as in "org.example.app.copy2", with the team that Apple ID
/// signing adds behind that. Nothing else has to be noted about it, and the Mac
/// and the phone, which both compile this file, recognize each other's copies.
enum AppCopies {
    /// Apple takes no longer bundle ids, and neither does a web install.
    static let longestIdentifier = 155
    /// "." and the team.
    private static let teamLength = 11

    private struct Parts {
        /// Without the copy's part and the team.
        var original: String
        var number: Int?
    }

    private static func parts(of identifier: String) -> Parts {
        // Signing an app that was signed before can add a second team.
        if let match = identifier.wholeMatch(of: #/(.+)\.copy([1-9][0-9]{0,3})(?:\.[A-Z0-9]+)*/#),
           let number = Int(match.2), number > 1 {
            return Parts(original: withoutTeam(String(match.1)), number: number)
        }
        return Parts(original: withoutTeam(identifier))
    }

    private static func withoutTeam(_ identifier: String) -> String {
        let base = String(identifier.dropLast(teamLength))
        return !base.isEmpty && UpdateRules.isSameBundle(identifier, as: base) ? base : identifier
    }

    // MARK: Recognizing

    static func isCopy(_ identifier: String) -> Bool { number(of: identifier) != nil }

    static func number(of copy: String) -> Int? { parts(of: copy).number }

    /// Whether `installed` is a copy of the app with the bundle id `identifier`
    /// and not that app itself, whoever signed the two.
    static func isCopy(_ installed: String, of identifier: String) -> Bool {
        let (copy, app) = (parts(of: installed), parts(of: identifier))
        return copy.number != nil && copy.number != app.number && isSame(copy, app)
    }

    /// The bundle id of the app this is a copy of.
    static func original(of copy: String) -> String? {
        let parts = parts(of: copy)
        return parts.number == nil ? nil : parts.original
    }

    private static func isSame(_ one: Parts, _ other: Parts) -> Bool {
        one.original.caseInsensitiveCompare(other.original) == .orderedSame
    }

    // MARK: Making

    /// The lowest number no installed app has. The app itself is the first.
    static func nextNumber(for identifier: String, among installed: some Sequence<String>) -> Int {
        let app = parts(of: identifier)
        let taken = Set(installed.map(parts).filter { isSame($0, app) }.compactMap(\.number))
        return (2...).first { !taken.contains($0) } ?? 2
    }

    /// The bundle id of a copy, before Apple ID signing adds the team. One
    /// that is there already stays at the end, or it would be added again.
    static func identifier(of identifier: String, number: Int) -> String {
        let original = parts(of: identifier).original
        let team = isCopy(identifier) ? "" : String(identifier.dropFirst(original.count))
        return "\(original).copy\(number)\(team)"
    }

    /// Whether Apple takes the id, with the team behind it.
    static func fits(_ identifier: String) -> Bool { identifier.utf8.count + teamLength <= longestIdentifier }

    static func name(of app: String, number: Int) -> String { "\(app) \(number)" }

    // MARK: Signed with a wildcard profile

    /// Whether a profile for `applicationIdentifier` may sign this bundle id.
    static func covers(_ applicationIdentifier: String, _ bundleIdentifier: String) -> Bool {
        let appID = applicationIdentifier.drop { $0 != "." }.dropFirst()
        return appID.hasSuffix("*") ? bundleIdentifier.hasPrefix(appID.dropLast()) : bundleIdentifier == appID
    }

    /// What the profile of an installed app says, as far as it is noted. A copy
    /// under a wildcard is signed for its own id, which keeps its logins apart,
    /// and that is what a device lists.
    static func profileIdentifier(listed: String?, noted: String?, bundleIdentifier: String) -> String? {
        guard let listed, let noted, noted.hasSuffix("*"), isCopy(bundleIdentifier),
              let team = noted.split(separator: ".").first, listed == "\(team).\(bundleIdentifier)" else { return listed }
        return noted
    }
}
