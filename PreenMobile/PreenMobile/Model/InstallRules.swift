// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The decisions around installing, as plain functions.
enum InstallRules {
    /// How an app gets signed, and which installed copy it takes the place of.
    struct Target: Equatable {
        var teamID: String
        /// The bundle id to ask a profile for. Apple ID signing adds the team
        /// to it when the app gets an App ID of its own.
        var bundleIdentifier: String
        /// Set when the app is signed under the App ID of the copy it replaces.
        var existingAppID: String?
        var replaces: Copy?
    }

    /// A sideloaded app on this phone.
    struct Copy: Equatable {
        var bundleIdentifier: String
        /// `<team>.<App ID>`; another copy may replace this one only with the same.
        var applicationIdentifier: String?
        var version: String?

        var teamID: String? { applicationIdentifier?.split(separator: ".").first.map(String.init) }
        var appID: String? {
            teamID.flatMap { team in applicationIdentifier.map { String($0.dropFirst(team.count + 1)) } }
        }
    }

    /// The bundle id Apple ID signing gives an app.
    static func ownBundleIdentifier(for bundleIdentifier: String, team: String) -> String {
        bundleIdentifier.hasSuffix(".\(team)") ? bundleIdentifier : "\(bundleIdentifier).\(team)"
    }

    /// The sideloaded apps on this phone: what it listed, completed with the
    /// records for the time before the first listing.
    static func copies(_ deviceApps: [DeviceApp], _ apps: [ManagedApp]) -> [Copy] {
        let listed = deviceApps.filter(\.isSideloaded).map {
            Copy(bundleIdentifier: $0.bundleIdentifier, applicationIdentifier: $0.applicationIdentifier, version: $0.version)
        }
        let known = Set(listed.map(\.bundleIdentifier))
        return listed + apps.filter { !known.contains($0.record.bundleIdentifier) }.map {
            Copy(bundleIdentifier: $0.record.bundleIdentifier, applicationIdentifier: $0.applicationIdentifier,
                 version: $0.version)
        }
    }

    // MARK: Places

    /// Nil for a paid team, which has no limit, and while no team is known.
    static func places(for account: PhoneTransfer.Account?, copies: [Copy]) -> AppPlaces? {
        guard let account, account.teams.first(where: { $0.id == account.teamID })?.isFree == true else { return nil }
        // iOS counts the apps of every free team together.
        let free = Set(account.teams.filter(\.isFree).map(\.id))
        return AppPlaces(used: copies.filter { $0.teamID.map(free.contains) ?? false }.count)
    }

    // MARK: Which app is replaced

    /// The installed app that a file with this bundle id is a version of. One
    /// signed for notifications has the same bundle id (`keepsIdentifier`).
    static func installedApp(for bundleIdentifier: String, in apps: [ManagedApp], origins: [AppOrigin],
                             account: PhoneTransfer.Account?, keepsIdentifier: Bool = false) -> ManagedApp? {
        guard !bundleIdentifier.isEmpty else { return nil }
        let own = account.map { ownBundleIdentifier(for: bundleIdentifier, team: $0.teamID) }
        // A second copy is from the same app, but never stands for it.
        let made = Set(origins.filter { $0.bundleIdentifier == bundleIdentifier }.map(\.installedBundleIdentifier)
            .filter { !AppCopies.isCopy($0, of: bundleIdentifier) })
        let replaceable = apps.filter { app in
            guard let team = app.applicationIdentifier?.split(separator: ".").first else { return true }
            // Only a paid team has one, and it cannot have notifications.
            let isWildcard = app.applicationIdentifier?.hasSuffix("*") == true
            guard let account else { return !isWildcard }
            return account.teams.contains { $0.id == team && !(isWildcard && ($0.isFree || keepsIdentifier)) }
        }
        if keepsIdentifier {
            // The Mac may have given it another id.
            return replaceable.first { $0.record.bundleIdentifier == bundleIdentifier }
                ?? replaceable.first { made.contains($0.record.bundleIdentifier) && $0.record.options.signsForNotifications }
        }
        return replaceable.first { $0.record.bundleIdentifier == own }
            ?? replaceable.first { made.contains($0.record.bundleIdentifier) }
            ?? replaceable.first { $0.record.bundleIdentifier == bundleIdentifier }
    }

    /// How to sign an app with this bundle id. `replaced` is the app the user
    /// was shown as the one being updated. Only a release of Preen may take
    /// Preen's own place. For notifications the app keeps its bundle id, so what
    /// has that id now has to make room (`keepsIdentifier`). A copy under a paid
    /// team's wildcard App ID is signed under it again, as on the Mac, but never
    /// for notifications, which a wildcard cannot have.
    static func target(for bundleIdentifier: String, replacing replaced: ManagedApp?, copies: [Copy],
                       account: PhoneTransfer.Account, ownBundleIdentifier preen: String, isPreenRelease: Bool = false,
                       keepsIdentifier: Bool = false, deviceApps: [DeviceApp] = []) throws -> Target {
        let own = ownBundleIdentifier(for: bundleIdentifier, team: account.teamID)
        let copy = if let replaced {
            copies.first { $0.bundleIdentifier == replaced.record.bundleIdentifier }
        } else if keepsIdentifier {
            copies.first { $0.bundleIdentifier == bundleIdentifier }
        } else {
            copies.first { $0.bundleIdentifier == own }
                ?? copies.first { $0.bundleIdentifier == bundleIdentifier && $0.teamID == account.teamID }
        }
        guard let copy else {
            guard own != preen else { throw PhoneProblem(.isPreen) }
            if places(for: account, copies: copies)?.isFull == true { throw PhoneProblem(.noPlace) }
            guard keepsIdentifier else { return Target(teamID: account.teamID, bundleIdentifier: own) }
            // From the App Store.
            if deviceApps.contains(where: { $0.bundleIdentifier == bundleIdentifier }) { throw PhoneProblem(.signedDifferently) }
            return Target(teamID: account.teamID, bundleIdentifier: bundleIdentifier)
        }
        // Moving to another bundle id would add a second app, not update this one.
        if keepsIdentifier, copy.bundleIdentifier != bundleIdentifier,
           replaced?.record.options.signsForNotifications != true { throw PhoneProblem(.signedDifferently) }
        guard (copy.bundleIdentifier == preen) == isPreenRelease else { throw PhoneProblem(.isPreen) }
        guard let team = copy.teamID, let appID = copy.appID, !appID.isEmpty else { throw PhoneProblem(.unknownApplication) }
        guard account.teams.contains(where: { $0.id == team }) else { throw PhoneProblem(keepsIdentifier && replaced == nil ? .signedDifferently : .otherTeam) }
        guard !appID.hasSuffix("*") || !keepsIdentifier && !isFree(team, in: account) else { throw PhoneProblem(.signedDifferently) }
        if let options = replaced?.record.options, options.needsMacFiles { throw PhoneProblem(.macFilesNeeded) }
        let hasOwnAppID = appID == copy.bundleIdentifier && appID.hasSuffix(".\(team)")
        return Target(teamID: team, bundleIdentifier: copy.bundleIdentifier, existingAppID: hasOwnAppID ? nil : appID,
                      replaces: copy)
    }

    static func isFree(_ teamID: String, in account: PhoneTransfer.Account) -> Bool {
        account.teams.first { $0.id == teamID }?.isFree == true
    }

    // MARK: Refusals

    /// Why this phone cannot run an app, as far as it is known.
    static func refusal(bundleIdentifier: String, minOSVersion: String?, families: [Int] = [], isEncrypted: Bool = false,
                        options: SigningOptions = .none, isPreenRelease: Bool = false,
                        systemVersion: String, kind: Device.Kind) -> PhoneProblem? {
        refusal(bundleIdentifier: bundleIdentifier, families: families, isEncrypted: isEncrypted, isPreenRelease: isPreenRelease)
            ?? limit(minOSVersion: minOSVersion, families: families, options: options, systemVersion: systemVersion, kind: kind)
    }

    /// What no option changes.
    static func refusal(bundleIdentifier: String, families: [Int] = [], isEncrypted: Bool = false,
                        isPreenRelease: Bool = false) -> PhoneProblem? {
        if !isPreenRelease, bundleIdentifier == PhoneTransfer.phoneBundleIdentifier { return PhoneProblem(.isPreen) }
        if isEncrypted { return PhoneProblem(.encryptedApp) }
        if !families.isEmpty, !families.contains(1), !families.contains(2) {
            return PhoneProblem(.otherPlatform, details: "UIDeviceFamily \(families)")
        }
        return nil
    }

    /// What iOS refuses only as long as the app's Info.plist says so.
    static func limit(minOSVersion: String?, families: [Int], options: SigningOptions, systemVersion: String,
                      kind: Device.Kind) -> PhoneProblem? {
        if kind == .iphone, families.contains(2), !families.contains(1), !options.removeDeviceLimits {
            return PhoneProblem(.padOnly, details: "UIDeviceFamily \(families)")
        }
        if !options.supportOlderOS, let minOSVersion, !SystemVersion.isSupported(minimum: minOSVersion, on: systemVersion) {
            return PhoneProblem(.systemTooOld(minOSVersion))
        }
        return nil
    }

    /// Why a profile and certificate from Apple must not be used for a target.
    static func refusal(of provision: AppProvision, for target: Target) -> PhoneProblem? {
        if let identifier = target.replaces?.applicationIdentifier, provision.applicationIdentifier != identifier {
            return PhoneProblem(.otherApplication, details: "\(provision.applicationIdentifier) ≠ \(identifier)")
        }
        let serial = RenewalRules.normalized(provision.certificateSerial)
        guard ([provision.certificateSerials] + provision.extensions.map(\.certificateSerials))
            .allSatisfy({ $0.map(RenewalRules.normalized).contains(serial) }) else {
            return PhoneProblem(.otherCertificate, details: "certificate \(serial) is not in the profile")
        }
        if provision.missingEntitlements.contains(AppCapabilities.networkExtension) {
            return PhoneProblem(.networkExtensionsOff, details: provision.applicationIdentifier)
        }
        if provision.missingEntitlements.contains(AppCapabilities.push) {
            return PhoneProblem(.notificationsOff, details: provision.applicationIdentifier)
        }
        return nil
    }

    // MARK: Afterwards

    enum Outcome: Equatable { case installed, withoutProfile, missing }

    /// Whether the phone has the app and the profile that lets it open.
    static func outcome(of provision: AppProvision, version: String, replacing old: Copy?, installed: [DeviceApp],
                        profiles: [InstalledProfile]) -> Outcome {
        guard let app = installed.first(where: { $0.bundleIdentifier == provision.bundleIdentifier }) else { return .missing }
        // Still the old copy.
        if let old = old?.version, app.version == old, old != version { return .missing }
        guard let expiry = RenewalRules.expiry(of: provision.applicationIdentifier, in: profiles) else { return .withoutProfile }
        // The two dates may be rounded differently.
        if let expected = provision.expiresAt, expiry < expected.addingTimeInterval(-60) { return .withoutProfile }
        return .installed
    }

    /// The options a new version is signed with. A version number the user set
    /// was meant for the version it was set on.
    static func options(for version: String, replacing record: InstallRecord?) -> SigningOptions {
        guard let record, record.mode != .keepSignature else { return .none }
        var options = record.options
        if record.installedVersion != version { options.bundleVersion = "" }
        return options
    }

    /// The name the user gave an app.
    static func name(for options: SigningOptions) -> String? {
        let name = options.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// What an app is called in the list. The name from the Mac stays until
    /// the user gives it another one or takes that back.
    static func name(of app: IncomingApp, options: SigningOptions, replacing record: InstallRecord?) -> String {
        if let name = name(for: options) { return name }
        guard let record, name(for: record.options) == nil else { return app.name }
        return record.appName
    }
}

extension SigningOptions {
    /// Tweaks, entitlements or an icon the Mac did not send: those files are
    /// on the Mac.
    var needsMacFiles: Bool { !injections.isEmpty || iconURL != nil || entitlementsURL != nil }
}
