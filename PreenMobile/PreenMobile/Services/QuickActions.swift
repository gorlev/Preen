// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit

/// "Tümünü Yenile" on Preen's icon on the Home Screen.
@MainActor
enum QuickActions {
    private static let renewAll = "com.preen.mobile.renew-all"

    /// Set while the app launches.
    static var model: PhoneModel? {
        didSet { if isWaiting { start() } }
    }
    /// An action that came before the model.
    private static var isWaiting = false

    /// Only while there is something to renew. iOS keeps the action when Preen
    /// is not running.
    static func update(canRenew: Bool) {
        UIApplication.shared.shortcutItems = canRenew ? [
            UIApplicationShortcutItem(type: renewAll, localizedTitle: String(localized: "Tümünü Yenile"), localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: "arrow.clockwise")),
        ] : []
    }

    @discardableResult
    static func perform(_ item: UIApplicationShortcutItem) -> Bool {
        guard item.type == renewAll else { return false }
        start()
        return true
    }

    private static func start() {
        isWaiting = model == nil
        guard let model else { return }
        Task { await model.renewOnRequest() }
    }
}

/// SwiftUI does not pass on the actions of the icon; iOS gives them to the
/// scene, or with its options when they start Preen.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { QuickActions.perform(item) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        QuickActions.perform(item)
    }
}
