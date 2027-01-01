// SPDX-License-Identifier: GPL-3.0-or-later
import BackgroundTasks
import UIKit
import UserNotifications

/// Connects the model to what iOS reports outside the views: coming to the
/// front, tapped notifications and time in the background.
@MainActor
final class AppEvents: NSObject {
    /// Also in Info.plist.
    private static let taskID = "com.preen.mobile.updates"
    private static let checkInterval: TimeInterval = 6 * 3_600

    private static var shared: AppEvents?

    private let model: PhoneModel
    /// The app of a tapped notification, until its update is known.
    private var tappedApp: String?
    private var isChecking = false

    /// Call once while the app launches; later is too late for iOS. Tests run
    /// inside the app and do without.
    static func start(with model: PhoneModel) {
        guard shared == nil, NSClassFromString("XCTestCase") == nil else { return }
        let events = AppEvents(model: model)
        shared = events
        events.start()
    }

    private init(model: PhoneModel) { self.model = model }

    private func start() {
        UNUserNotificationCenter.current().delegate = self
        ReminderScheduler.registerActions()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskID, using: .main) { task in
            MainActor.assumeIsolated { Self.shared?.run(task) }
        }
        observe(UIApplication.didBecomeActiveNotification) { $0.becameActive() }
        observe(UIApplication.didEnterBackgroundNotification) { $0.scheduleCheck() }
        observe(UIApplication.backgroundRefreshStatusDidChangeNotification) { $0.readBackgroundStatus() }
        followModel()
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (AppEvents) -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.shared.map(action) }
        }
    }

    private func becameActive() {
        readBackgroundStatus()
        Task {
            isChecking = true
            await model.checkForUpdatesIfDue()
            isChecking = false
            openTappedApp(isFinal: true)
        }
    }

    private func readBackgroundStatus() {
        model.sources.isBackgroundRefreshOff = UIApplication.shared.backgroundRefreshStatus != .available
    }

    // MARK: Changes in the model

    /// The apps and origins are read after the app came to the front, and
    /// change with every install.
    private func followModel() {
        withObservationTracking {
            _ = (model.apps, model.state?.origins, model.state?.macSources)
        } onChange: {
            // Called before the change.
            Task { @MainActor in
                Self.shared?.modelChanged()
                Self.shared?.followModel()
            }
        }
    }

    private func modelChanged() {
        if model.mergeMacSources() {
            Task { await model.checkForUpdates(olderThan: PhoneModel.updateCheckAge) }
        } else {
            model.findUpdates()
        }
        openTappedApp()
    }

    // MARK: In the background

    /// iOS picks the time; this is the earliest.
    private func scheduleCheck() {
        let request = BGAppRefreshTaskRequest(identifier: Self.taskID)
        let last = model.sources.list.checkedAt ?? .distantPast
        request.earliestBeginDate = max(min(last, Date()).addingTimeInterval(Self.checkInterval),
                                        Date().addingTimeInterval(15 * 60))
        // Refused while Background App Refresh is off, which Settings shows.
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Only reads the sources and posts notifications.
    private func run(_ task: BGTask) {
        let sources = model.sources
        let work = Task {
            await model.checkForUpdates(olderThan: PhoneModel.updateCheckAge)
            scheduleCheck()
            task.setTaskCompleted(success: true)
        }
        // What waits for an answer ends at once then, and with it the work.
        task.expirationHandler = {
            Task { @MainActor in
                sources.stopReloading()
                work.cancel()
            }
        }
    }

    // MARK: Tapped notifications

    private func tapped(_ id: String, app: String?) {
        if id.hasPrefix(UpdateAnnouncement.idPrefix), let app {
            tappedApp = app
            openTappedApp(isFinal: !isChecking && UIApplication.shared.applicationState == .active)
        } else {
            model.route = id.hasPrefix(ExpiryReminders.appleTVPrefix) ? .settings : .apps
        }
    }

    /// Opens the update once the apps and sources are read, which takes a
    /// moment after a launch. `isFinal`: an update not known by now is gone.
    private func openTappedApp(isFinal: Bool = false) {
        guard let tappedApp else { return }
        if let app = model.apps.first(where: { $0.record.bundleIdentifier == tappedApp }),
           model.sources.updates[app.id] != nil {
            model.route = .update(app.id)
        } else if isFinal {
            model.route = .apps
        } else {
            return
        }
        self.tappedApp = nil
    }
}

extension AppEvents: UNUserNotificationCenterDelegate {
    /// While Preen is open its own screen shows what runs out, so only new
    /// versions get a banner.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.identifier.hasPrefix(UpdateAnnouncement.idPrefix) ? [.banner, .list, .sound] : [.list]
    }

    /// With a completion handler: UIKit wants it called on the main thread and
    /// ends the app otherwise, which the async form does not see to.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        MainActor.assumeIsolated { received(response) }
        done()
    }

    private func received(_ response: UNNotificationResponse) {
        let request = response.notification.request
        switch response.actionIdentifier {
        case ReminderScheduler.renewAction:
            Task { await model.renewOnRequest() }
        case UNNotificationDefaultActionIdentifier:
            tapped(request.identifier, app: request.content.userInfo[UpdateAnnouncement.appKey] as? String)
        default: break
        }
    }
}
