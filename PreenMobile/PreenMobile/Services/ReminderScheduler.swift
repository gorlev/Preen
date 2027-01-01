// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UserNotifications

protocol ReminderScheduling: Sendable {
    /// Asks for permission if the user has not decided yet.
    func requestPermission() async -> Bool
    func isAllowed() async -> Bool
    /// Replaces every reminder scheduled before.
    func schedule(_ reminders: [ExpiryReminder]) async
    /// Shows a notification about new versions now. False when iOS refused.
    func announce(_ announcement: UpdateAnnouncement) async -> Bool
    /// Preen has to close for its own update; this brings the user back.
    func remindToReopen() async
    func forgetReopening() async
}

extension ReminderScheduling {
    func announce(_ announcement: UpdateAnnouncement) async -> Bool { false }
    func remindToReopen() async {}
    func forgetReopening() async {}
}

struct ReminderScheduler: ReminderScheduling {
    private static let reopenID = "reopen"
    /// Long enough for iOS to put the new Preen in place.
    private static let reopenDelay: TimeInterval = 12
    static let renewAction = "renew"
    private static let renewCategory = "renewable"

    /// The button under a reminder. It opens Preen: iOS lets it reach this
    /// phone's services only in front.
    static func registerActions() {
        let renew = UNNotificationAction(identifier: renewAction, title: String(localized: "Tümünü Yenile"), options: .foreground,
                                         icon: UNNotificationActionIcon(systemImageName: "arrow.clockwise"))
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: renewCategory, actions: [renew], intentIdentifiers: []),
        ])
    }

    func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func isAllowed() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional || status == .ephemeral
    }

    func schedule(_ reminders: [ExpiryReminder]) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ExpiryReminders.allIDs)
        for reminder in reminders {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            content.threadIdentifier = "expiry"
            if reminder.isRenewable { content.categoryIdentifier = Self.renewCategory }
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }

    func announce(_ announcement: UpdateAnnouncement) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = announcement.title
        content.body = announcement.body
        content.sound = .default
        content.threadIdentifier = "updates"
        if let app = announcement.app { content.userInfo = [UpdateAnnouncement.appKey: app] }
        let id = UpdateAnnouncement.idPrefix + UUID().uuidString
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }

    func remindToReopen() async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Preen güncelleniyor")
        content.body = String(localized: "Tamamlamak için dokunup Preen'i yeniden açın.")
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: Self.reopenID, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: Self.reopenDelay, repeats: false)))
    }

    func forgetReopening() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.reopenID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.reopenID])
    }
}

extension ExpiryReminder {
    /// Whether renewing on this phone helps.
    var isRenewable: Bool {
        switch subject {
        case .preen: true
        case .app(_, let renewable): renewable
        case .ownCertificate, .otherAccount, .appleTV: false
        }
    }

    var title: String {
        switch subject {
        case .preen: String(localized: "Preen'in süresi \(daysBefore) gün sonra doluyor")
        case .app(let name, _), .ownCertificate(let name), .otherAccount(let name):
            String(localized: "“\(name)” uygulamasının süresi \(daysBefore) gün sonra doluyor")
        case .appleTV(let name, _):
            String(localized: "Apple TV'deki “\(name)” uygulamasının süresi \(daysBefore) gün sonra doluyor")
        }
    }

    var body: String {
        switch subject {
        case .preen:
            String(localized: "Süresi dolunca Preen açılmaz ve yalnızca Mac'ten kurtarılabilir. Wi-Fi'ye bağlanıp şimdi yenileyin.")
        case .app(_, renewable: true):
            String(localized: "Wi-Fi'ye bağlanın ve Preen'de “Tümünü Yenile”ye dokunun.")
        case .app(_, renewable: false):
            String(localized: "Bu uygulamayı Mac'teki Preen ile yenileyin.")
        case .ownCertificate:
            String(localized: "Sertifikanız için yeni bir profil indirip Preen'in ayarlarında ekleyin.")
        case .otherAccount:
            String(localized: "Preen'in ayarlarında imzalandığı Apple ID ile giriş yapıp yenileyin.")
        case .appleTV(_, let renewal):
            switch renewal {
            case .here: String(localized: "Apple TV'yi açın ve Preen'de Ayarlar › Apple TV ekranından yenileyin.")
            case .ownCertificate: String(localized: "Kendi sertifikanızla imzalandı. Süreyi uzatmak için yeni bir tvOS profili ekleyip uygulamayı yeniden kurun.")
            case .otherAccount: PhoneProblem(.appleTV(.otherAccount)).message
            case .needsInstall: PhoneProblem(.appleTV(.needsInstall)).message
            }
        }
    }
}
