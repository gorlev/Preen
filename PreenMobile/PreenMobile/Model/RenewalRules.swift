// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The decisions around renewing, as plain functions.
enum RenewalRules {
    /// Most urgent first; apps without a date last.
    static func byUrgency(_ apps: [ManagedApp]) -> [ManagedApp] {
        apps.sorted {
            let (a, b) = ($0.expiresAt ?? .distantFuture, $1.expiresAt ?? .distantFuture)
            return a == b ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : a < b
        }
    }

    /// Preen first, because nothing can be renewed here once it has run out,
    /// then by urgency.
    static func queue(_ apps: [ManagedApp]) -> [ManagedApp] {
        let sorted = byUrgency(apps.filter(\.isRenewable))
        return sorted.filter(\.isPreen) + sorted.filter { !$0.isPreen }
    }

    /// Why a new profile must not be installed for an app, or nil. A profile
    /// for another App ID or without the app's certificate would not renew it.
    static func refusal(of profile: RenewedProfile, applicationIdentifier: String?,
                        certificateSerial: String?) -> PhoneProblem? {
        guard let applicationIdentifier else { return PhoneProblem(.unknownApplication) }
        return switch ProfileRenewal.mismatch(of: profile, applicationIdentifier: applicationIdentifier, certificateSerial: certificateSerial) {
        case .application(let details): PhoneProblem(.otherApplication, details: details)
        case .certificate(let details): PhoneProblem(.otherCertificate, details: details)
        case nil: nil
        }
    }

    static func normalized(_ serial: String) -> String { CertificateSerial.normalized(serial) }

    static func isLater(_ new: Date, than old: Date?) -> Bool {
        old.map { new > $0 } ?? true
    }

    /// The team to ask for a profile: the one the app was signed by when the
    /// account has it, otherwise the account's.
    static func team(for applicationIdentifier: String?, in account: PhoneTransfer.Account) -> String {
        let prefix = applicationIdentifier?.split(separator: ".").first.map(String.init)
        return account.teams.first { $0.id == prefix }?.id ?? account.teamID
    }

    /// Whether none of the account's teams signed the app. False while the app's
    /// signature or the teams are not known.
    static func isFromOtherAccount(_ applicationIdentifier: String?, than account: PhoneTransfer.Account?) -> Bool {
        guard let team = applicationIdentifier?.split(separator: ".").first, let teams = account?.teams,
              !teams.isEmpty else { return false }
        return !teams.contains { $0.id == team }
    }

    /// When the installed profiles let an app open for the last time.
    static func expiry(of applicationIdentifier: String?, in profiles: [InstalledProfile]) -> Date? {
        ProfileRenewal.expiry(of: applicationIdentifier, in: profiles)
    }

    /// The same for an app signed with one of the user's certificates: other
    /// certificates may have profiles for the same App ID, and the certificate
    /// itself can run out first.
    static func expiry(for certificate: PhoneCertificate, extensions: [String] = [], in profiles: [InstalledProfile]) -> Date? {
        let own = profiles.filter { $0.certificateSerials?.map(normalized).contains(certificate.serial) ?? true }
        return expiry(ofAll: [certificate.applicationIdentifier] + extensions, in: own).map { min($0, certificate.certificateExpiresAt) }
    }

    /// The app needs all of them, so nil when one is not installed.
    static func expiry(ofAll identifiers: [String?], in profiles: [InstalledProfile]) -> Date? {
        ProfileRenewal.expiry(ofAll: identifiers, in: profiles)
    }

    /// Brings the records up to date with this phone. A list without Preen
    /// itself is incomplete and removes nothing.
    static func apps(from records: [InstallRecord], installed: [DeviceApp], profiles: [InstalledProfile],
                     certificates: [PhoneCertificate] = [], account: PhoneTransfer.Account? = nil,
                     ownBundleIdentifier: String) -> [ManagedApp] {
        let isComplete = installed.contains { $0.bundleIdentifier == ownBundleIdentifier }
        return records.compactMap { record in
            let app = installed.first { $0.bundleIdentifier == record.bundleIdentifier }
            if app == nil, isComplete { return nil }
            let identifier = app?.applicationIdentifier ?? record.applicationIdentifier
            var managed = ManagedApp(record: record, applicationIdentifier: identifier,
                                     version: app?.version ?? record.installedVersion,
                                     isPreen: record.bundleIdentifier == ownBundleIdentifier)
                .signed(by: certificates).compared(with: account)
            let extensions = Array((record.extensionIdentifiers ?? [:]).values)
            let date = managed.certificate.map { expiry(for: $0, extensions: extensions, in: profiles) }
                ?? expiry(ofAll: [identifier] + extensions, in: profiles)
            if let date { managed.record.expiresAt = date }
            managed.openURL = app.flatMap { AppLink.url(for: $0, among: installed) }
            return managed
        }
    }
}
