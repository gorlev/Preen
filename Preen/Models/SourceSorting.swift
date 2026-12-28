// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The order of the apps on a source page.
enum SourceSort: String, CaseIterable {
    /// As the source lists them.
    case source
    case name
    case updated
    case size

    func sorted(_ apps: [StoreApp]) -> [StoreApp] {
        switch self {
        case .source: return apps
        case .name:
            return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .updated:
            return apps.sorted { ($0.latest?.date ?? .distantPast) > ($1.latest?.date ?? .distantPast) }
        case .size:
            return apps.sorted { ($0.latest?.sizeBytes ?? 0) > ($1.latest?.sizeBytes ?? 0) }
        }
    }
}

/// Categories are free text in a source; "Games" and "game" are the same to
/// the reader, so they are compared by the name shown.
enum SourceCategory {
    static func titles(in apps: [StoreApp]) -> [String] {
        Set(apps.compactMap(title)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func title(of app: StoreApp) -> String? {
        guard let raw = app.category?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        return categoryTitle(raw)
    }
}
