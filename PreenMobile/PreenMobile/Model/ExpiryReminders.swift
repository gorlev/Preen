// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A local notification before an app runs out.
struct ExpiryReminder: Equatable, Sendable {
    enum Subject: Equatable, Sendable {
        case preen
        case app(name: String, renewable: Bool)
        /// Waits for a profile or certificate from the user.
        case ownCertificate(name: String)
        /// Waits for the user to sign in with the Apple ID it was signed with.
        case otherAccount(name: String)
        case appleTV(name: String, renewal: AppleTVApp.Renewal)
    }

    var id: String
    var date: Date
    var daysBefore: Int
    var subject: Subject
}

enum ExpiryReminders {
    static let leadDays = [3, 1]
    static let idPrefix = "expiry."
    static let appleTVPrefix = idPrefix + "tv."
    /// Every id a reminder can have, to replace the ones scheduled before.
    static let allIDs = ["preen", "app", "mac", "tv"].flatMap { key in leadDays.map { id(key, $0) } }

    private static func id(_ key: String, _ days: Int) -> String { "\(idPrefix)\(key).\(days)" }

    private static let day: TimeInterval = 86_400

    /// Reminders 3 days and 1 day before the earliest expiry. Preen has its
    /// own, because it cannot open any more afterwards; other apps that run
    /// out within a day of it are renewed in the same go and stay silent.
    static func plan(for apps: [ManagedApp], now: Date) -> [ExpiryReminder] {
        let sorted = RenewalRules.byUrgency(apps.filter { $0.expiresAt != nil })
        let preen = sorted.first(where: \.isPreen)
        let renewable = sorted.first { !$0.isPreen && $0.isRenewable }.flatMap { app in
            isCovered(app, by: preen?.isRenewable == true ? preen : nil) ? nil : app
        }
        let macOnly = sorted.first { !$0.isPreen && !$0.isRenewable }

        return [("preen", preen), ("app", renewable), ("mac", macOnly)].flatMap { key, app -> [ExpiryReminder] in
            guard let app, let expiry = app.expiresAt else { return [] }
            return reminders(key, before: expiry, about: subject(for: app), now: now)
        }
    }

    /// The same for the apps on Apple TVs, which may sleep whenever this phone
    /// renews. One that has run out does not hide the next.
    static func plan(for apps: [AppleTVApp], account: PhoneTransfer.Account?, now: Date) -> [ExpiryReminder] {
        let next = apps.filter { ($0.expiresAt ?? .distantPast) > now }.min { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        guard let next, let expiry = next.expiresAt else { return [] }
        return reminders("tv", before: expiry, about: .appleTV(name: next.name, renewal: next.renewal(for: account)), now: now)
    }

    private static func reminders(_ key: String, before expiry: Date, about subject: ExpiryReminder.Subject, now: Date) -> [ExpiryReminder] {
        leadDays.compactMap { days in
            let date = expiry.addingTimeInterval(-Double(days) * day)
            return date > now ? ExpiryReminder(id: id(key, days), date: date, daysBefore: days, subject: subject) : nil
        }
    }

    private static func subject(for app: ManagedApp) -> ExpiryReminder.Subject {
        if app.renewal == .otherAccount { return .otherAccount(name: app.name) }
        if app.isPreen { return .preen }
        if [.needsProfile, .needsCertificate].contains(app.renewal) { return .ownCertificate(name: app.name) }
        return .app(name: app.name, renewable: app.isRenewable)
    }

    private static func isCovered(_ app: ManagedApp, by preen: ManagedApp?) -> Bool {
        guard let own = preen?.expiresAt, let date = app.expiresAt else { return false }
        return own.timeIntervalSince(date) < day
    }
}
