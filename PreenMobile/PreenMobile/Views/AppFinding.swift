// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The order of the installed apps.
enum AppSort: String, CaseIterable {
    /// The one that stops opening first on top.
    case timeLeft
    case name

    func sorted(_ apps: [ManagedApp]) -> [ManagedApp] {
        switch self {
        case .timeLeft: RenewalRules.byUrgency(apps)
        case .name: apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

/// Search in the names of the installed apps.
enum AppSearch {
    /// Fewer apps than this are seen at a glance, so nothing is offered to
    /// find one.
    static let minimumCount = 4

    static func matches(_ name: String, _ query: String) -> Bool {
        let query = simplified(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return query.isEmpty || simplified(name).contains(query)
    }

    /// Without case and accents. The same for every language, because in
    /// Turkish "instagram" would not find "Instagram" otherwise.
    private static func simplified(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ı", with: "i")
    }
}
