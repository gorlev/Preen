// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One app in the list: what the Mac recorded, completed with what this phone
/// says about it.
struct ManagedApp: Identifiable, Equatable, Sendable {
    var record: InstallRecord
    /// The signed `application-identifier` of the copy on this phone.
    var applicationIdentifier: String?
    var version: String?
    var isPreen: Bool
    /// The user's certificate it was signed with, when it is on this phone.
    var certificate: PhoneCertificate?
    /// Signed with an Apple ID that is not the one signed in here.
    var isFromOtherAccount = false
    /// Opens the app; nil when nothing is known that opens only this one.
    var openURL: URL?

    var id: UUID { record.id }
    var name: String { record.appName }
    var expiresAt: Date? { record.expiresAt }

    enum Renewal: Equatable, Sendable {
        case here
        /// The stored profile lasts no longer than the installed one.
        case needsProfile
        /// Signed on this phone, with a certificate that was deleted since.
        case needsCertificate
        /// Apple gives this account no profile for it, and asking would use
        /// up an App ID.
        case otherAccount
        case onMac
    }

    /// Profiles come from the Apple ID, or from the user for a certificate.
    var renewal: Renewal {
        if record.mode == .appleID { return isFromOtherAccount ? .otherAccount : .here }
        guard record.mode == .certificate else { return .onMac }
        if let certificate {
            // The dates may be rounded differently.
            let lasts = certificate.expiry(for: record)?.timeIntervalSince(record.expiresAt ?? .distantPast)
            return lasts ?? 0 > 60 ? .here : .needsProfile
        }
        // The Mac knows the certificates of its own installs.
        return record.certificateID == nil && record.certificateSerial != nil ? .needsCertificate : .onMac
    }

    var isRenewable: Bool { renewal == .here }

    /// Whether a new version can be signed on this phone in its place.
    var isSignedHere: Bool { record.mode == .appleID ? !isFromOtherAccount : certificate != nil }

    /// Whether `version` is the installed one, also when one of the two is
    /// written "1.0" and the other "1.0.0".
    func hasVersion(_ version: String) -> Bool {
        guard let own = SourcesModel.installedVersion(of: self) else { return false }
        return !UpdateRules.isDowngrade(to: version, from: own) && !UpdateRules.isDowngrade(to: own, from: version)
    }

    /// Whether `version` is older than the installed one.
    func goesBack(to version: String) -> Bool {
        guard !version.isEmpty, let own = SourcesModel.installedVersion(of: self) else { return false }
        return UpdateRules.isDowngrade(to: version, from: own)
    }

    func signed(by certificates: [PhoneCertificate]) -> ManagedApp {
        var app = self
        app.certificate = certificates.first { $0.signed(self) }
        return app
    }

    func compared(with account: PhoneTransfer.Account?) -> ManagedApp {
        var app = self
        app.isFromOtherAccount = RenewalRules.isFromOtherAccount(applicationIdentifier, than: account)
        return app
    }

    /// Calendar days until the app stops opening; negative once it has.
    func daysLeft(at now: Date, calendar: Calendar = .current) -> Int? {
        guard let expiresAt else { return nil }
        if expiresAt <= now { return -1 }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                       to: calendar.startOfDay(for: expiresAt)).day
    }
}

enum RenewalStatus: Equatable, Sendable {
    case waiting
    case renewing
    case renewed
    case failed(PhoneProblem)
}
