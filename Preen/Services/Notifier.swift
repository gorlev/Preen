// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UserNotifications

/// Posts Preen's notifications and handles clicks on them.
///
/// The system answers a permission request only once the user has decided, and
/// silently drops anything posted before that. `deliver` therefore waits for
/// the answer and reports whether the notification was really handed over, so
/// callers never mark something as announced that nobody could see.
@MainActor
final class Notifier: NSObject {
    static let shared = Notifier()

    /// What a notification is about, which decides what a click opens.
    enum Topic: String {
        /// New versions of Library apps.
        case appUpdates
        /// A new version of Preen itself.
        case preenUpdate
        /// Preen on an iPhone is older than the copy in this app.
        case phoneUpdate
        /// A renewed install, or one that could not be renewed.
        case refresh
        /// Apple asked for a verification code during a background sign-in.
        case appleCode
    }

    /// Set by the app delegate. The string is the Library app's id, if any.
    var onOpen: ((Topic, String?) -> Void)?

    nonisolated private static let topicKey = "topic"
    nonisolated private static let subjectKey = "subject"

    /// Must run before the app finishes launching, so a click that launches
    /// Preen is delivered too.
    func activate() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks for permission if the user has not decided yet.
    @discardableResult
    func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        case .denied:
            return false
        default:
            return true
        }
    }

    /// True when the user turned Preen's notifications off in System Settings.
    func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// Posts a notification and returns whether the system accepted it. A new
    /// one with the same `identifier` replaces the old one.
    @discardableResult
    func deliver(_ topic: Topic, identifier: String, title: String, body: String,
                 subject: String? = nil) async -> Bool {
        guard await requestPermission() else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = topic.rawValue
        var info = [Self.topicKey: topic.rawValue]
        if let subject { info[Self.subjectKey] = subject }
        content.userInfo = info
        do {
            try await UNUserNotificationCenter.current()
                .add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }

    func withdraw(identifier: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    /// Without this, macOS shows no banner while Preen is the active app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let topic = (info[Self.topicKey] as? String).flatMap(Topic.init(rawValue:)) {
            let subject = info[Self.subjectKey] as? String
            Task { @MainActor in self.onOpen?(topic, subject) }
        }
        completionHandler()
    }
}
