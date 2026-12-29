// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How far adding the ready-made shortcut has got. Shortcuts does not tell what
/// happened there, so coming back counts as done, and every step can be opened
/// again. Only the last one is certain: the shortcut's link reaches Preen.
enum ShortcutSetup: Int, CaseIterable {
    case add, turnOn, run, finished

    static let key = "preen.shortcutSetup"

    /// Opens `preen://renew` every three days at 20:00. Preen's own action would
    /// not do: its bundle id differs for each Apple account.
    private static let shared = URL(string: "https://www.icloud.com/shortcuts/d9e50d07f1524abfb9b88662bf2b304b")!

    var url: URL {
        switch self {
        case .add: Self.shared
        case .turnOn, .finished: URL(string: "shortcuts://open-shortcut?name=Preen")!
        case .run: URL(string: "shortcuts://run-shortcut?name=Preen")!
        }
    }

    var afterReturning: ShortcutSetup {
        switch self {
        case .add: .turnOn
        case .turnOn: .run
        case .run, .finished: self
        }
    }

    /// The link may also come from elsewhere while the steps are not done yet.
    static func renewLinkArrived(defaults: UserDefaults = .standard) {
        if defaults.integer(forKey: key) == run.rawValue { defaults.set(finished.rawValue, forKey: key) }
    }
}
