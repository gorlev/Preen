// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How newer versions of installed apps are found in sources, as plain
/// functions. The Mac and the phone app both compile this file.
enum UpdateRules {
    /// True when `candidate` is a later version than `current` ("2.10" > "2.9").
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        candidate.trimmingCharacters(in: .whitespaces)
            .compare(current.trimmingCharacters(in: .whitespaces), options: .numeric) == .orderedDescending
    }

    /// Whether installing `version` over `installed` goes back to an older
    /// one. "1.0" and "1.0.0" are the same here: sources and apps often write
    /// the same version differently.
    static func isDowngrade(to version: String, from installed: String) -> Bool {
        func shortened(_ text: String) -> String {
            var text = text.trimmingCharacters(in: .whitespaces)
            while text.hasSuffix(".0") { text.removeLast(2) }
            return text
        }
        return isNewer(shortened(installed), than: shortened(version))
    }

    /// Whether an app with `installed` as its bundle id on a device is `base`:
    /// under its own id, or with the team id that Apple ID signing appends.
    static func isSameBundle(_ installed: String, as base: String) -> Bool {
        if installed == base { return true }
        guard installed.hasPrefix(base + ".") else { return false }
        let suffix = installed.dropFirst(base.count + 1)
        return suffix.count == 10 && suffix.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
    }

    /// One installed copy that a new version would replace.
    struct Installed {
        var version: String
        var systemVersion: String?
        /// Signed so that it also runs on older systems than it asks for.
        var ignoresMinimumSystem = false
    }

    /// The first of `versions`, which sources list newest first, worth offering:
    /// not older than `current`, later than the one the user skipped and, for
    /// an app that is installed, later than a copy whose device can run it.
    static func offeredVersion(among versions: [AppVersion], current: String, skipped: String?,
                               ignoresUpdates: Bool, installs: [Installed]) -> AppVersion? {
        if ignoresUpdates { return nil }
        return versions.first { version in
            if isNewer(current, than: version.version) { return false }
            if let skipped, !isNewer(version.version, than: skipped) { return false }
            if installs.isEmpty { return isNewer(version.version, than: current) }
            return installs.contains {
                isNewer(version.version, than: $0.version) && ($0.ignoresMinimumSystem
                    || SystemVersion.isSupported(minimum: version.minOSVersion, on: $0.systemVersion))
            }
        }
    }

    /// The source entries `isMatch` accepts, limited to the source the app came
    /// from (`isOwn`) while that one still lists it. Where a source has several
    /// builds of the app, the one called `name` is meant.
    static func candidates(in sources: [Source], named name: String? = nil, isMatch: (StoreApp) -> Bool,
                           isOwn: (Source) -> Bool) -> [(source: Source, app: StoreApp)] {
        let found = sources.compactMap { source -> (source: Source, app: StoreApp)? in
            let builds = source.apps.filter(isMatch)
            return (builds.first { $0.name == name } ?? builds.first).map { (source, $0) }
        }
        let own = found.filter { isOwn($0.source) }
        return own.isEmpty ? found : own
    }
}
