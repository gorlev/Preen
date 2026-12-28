// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// An APT repository of tweaks, as used by Cydia, Sileo and Zebra.
struct TweakRepo: Identifiable, Hashable, Sendable {
    var id: URL { url }
    /// The repository's base address, always ending in a slash.
    var url: URL
    var name: String
    var summary: String?
    var iconURL: URL?
    /// Free tweaks, sorted by name. Newest version of each.
    var tweaks: [TweakPackage]
    /// Packages that are not listed: paid ones, themes, command line tools.
    var hiddenCount: Int
    /// Every free package, so dependencies that are not tweaks are found too.
    var packages: [TweakPackage]
}

/// One package of a repository.
struct TweakPackage: Identifiable, Hashable, Sendable {
    var id: String { identifier }
    var identifier: String
    var name: String
    var version: String
    var architecture: String
    var author: String
    var summary: String
    var section: String?
    var downloadURL: URL
    var sizeBytes: Int64
    /// Lower-case hex digest the downloaded file has to match.
    var sha256: String
    /// Each entry is one requirement: any of its package names satisfies it.
    var dependencies: [[String]]
    /// Other names this package answers to.
    var provides: [String]
    var iconURL: URL?
    /// The package's page on the web.
    var pageURL: URL?

    /// Names packages use for the hooking library, which Preen adds itself.
    static let hookingLibraries: Set<String> = [
        "mobilesubstrate", "ellekit", "com.saurik.substrate", "com.ex.substitute",
        "org.coolstar.libhooker", "com.ex.libsubstitute"
    ]

    /// Packages that change apps depend on a hooking library or are filed
    /// under "Tweaks"; themes and command line tools are neither.
    var isTweak: Bool {
        section?.lowercased().hasPrefix("tweak") == true
            || dependencies.contains { !Self.hookingLibraries.isDisjoint(with: $0) }
    }
}

/// What has to be added to an app for one tweak.
struct TweakPlan: Equatable, Sendable {
    /// Dependencies first, the tweak itself last.
    var packages: [TweakPackage]
    /// Names of required packages that no added repository offers for free.
    var missing: [String]

    /// Requirements that say something about a jailbroken system and mean
    /// nothing inside an app.
    private static func isPartOfTheSystem(_ name: String) -> Bool {
        TweakPackage.hookingLibraries.contains(name)
            || ["firmware", "firmware-sbin", "preferenceloader", "dpkg", "bash", "coreutils", "uikittools",
                "cydia", "sudo", "ldid", "base", "essential", "org.swift.libswift"].contains(name)
            || name.hasPrefix("gsc.") || name.hasPrefix("cy+")
    }

    /// Follows the dependencies of `tweak`, looking in its own repository
    /// before the others.
    static func make(for tweak: TweakPackage, in repo: TweakRepo, others: [TweakRepo] = []) -> TweakPlan {
        let repos = [repo] + others.filter { $0.url != repo.url }
        func find(_ name: String) -> TweakPackage? {
            for repo in repos {
                if let match = repo.packages.first(where: { $0.identifier == name })
                    ?? repo.packages.first(where: { $0.provides.contains(name) }) { return match }
            }
            return nil
        }
        var plan = TweakPlan(packages: [], missing: [])
        var visited: Set<String> = []
        func add(_ package: TweakPackage) {
            guard visited.insert(package.identifier).inserted else { return }
            for alternatives in package.dependencies where !alternatives.contains(where: isPartOfTheSystem) {
                if let match = alternatives.lazy.compactMap(find).first {
                    add(match)
                } else if let name = alternatives.first, !plan.missing.contains(name) {
                    plan.missing.append(name)
                }
            }
            plan.packages.append(package)
        }
        add(tweak)
        return plan
    }
}

/// Which apps a tweak is made for, from the filter files in its package.
struct TweakTargets: Equatable, Sendable {
    var bundleIdentifiers: Set<String>

    enum Fit: Equatable {
        /// Made for this app, or for every app.
        case fits
        /// Made for other apps.
        case otherApp
        /// Only changes parts of iOS, which needs a jailbreak.
        case systemOnly
        /// The package does not say.
        case unknown
    }

    /// Libraries every app loads: a tweak that names one applies to all apps.
    private static let everyApp: Set<String> = ["com.apple.uikit", "com.apple.foundation", "com.apple.corefoundation"]

    /// True when nothing but iOS itself is changed.
    var isSystemOnly: Bool { fit(for: "") == .systemOnly }

    func fit(for bundleIdentifier: String) -> Fit {
        let targets = Set(bundleIdentifiers.map { $0.lowercased() })
        if targets.isEmpty { return .unknown }
        if targets.contains(bundleIdentifier.lowercased()) || !targets.isDisjoint(with: Self.everyApp) { return .fits }
        return targets.allSatisfy { $0.hasPrefix("com.apple.") } ? .systemOnly : .otherApp
    }
}
