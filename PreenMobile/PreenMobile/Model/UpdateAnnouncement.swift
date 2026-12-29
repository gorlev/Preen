// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The notification about versions found since the last check.
struct UpdateAnnouncement: Equatable, Sendable {
    static let idPrefix = "update."
    /// Holds the bundle id in the notification.
    static let appKey = "app"

    struct Item: Equatable, Sendable {
        var bundleIdentifier: String
        var name: String
        var version: String
        /// Preen itself, which the Mac installs.
        var isFromMac = false
        /// The user wants no notifications from its source.
        var isMuted = false

        /// Names one version of one app, which is announced once.
        var key: String { "\(bundleIdentifier):\(version)" }
    }

    var items: [Item]

    /// The bundle id of the app it is about, when it is about one.
    var app: String? { items.count == 1 ? items[0].bundleIdentifier : nil }

    /// Several versions found together share a notification. Nil without any.
    init?(_ items: [Item]) {
        guard !items.isEmpty else { return nil }
        self.items = items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var title: String {
        items.count == 1
            ? String(localized: "\(items[0].name) \(items[0].version) çıktı")
            : String(localized: "\(items.count) uygulama için güncelleme var")
    }

    var body: String {
        items.count == 1
            ? items[0].isFromMac ? String(localized: "Mac'teki Preen'i güncelleyin, sonra oradan bu iPhone'a kurun.")
                : String(localized: "Güncellemek için dokunun.")
            : items.map { "\($0.name) \($0.version)" }.formatted(.list(type: .and, width: .narrow))
    }
}
