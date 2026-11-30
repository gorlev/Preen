// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What the Preen widget shows: the installs that run out soonest and the
/// Library apps with an update. Preen writes it whenever either changes and
/// the widget only reads it. This file is compiled into both targets.
///
/// The widget is sandboxed and Preen has no developer team, so an App Group
/// container is not available. Instead the widget gets read-only access to
/// one folder, `~/Library/Application Support/Preen/Widget/` (see
/// PreenWidget.entitlements), and the snapshot holds nothing beyond what the
/// widget draws: names and dates, no device identifiers or credentials.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Refresh: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var appName: String
        var deviceName: String
        var expiresAt: Date
    }

    /// Soonest first.
    var refreshes: [Refresh]
    var updateCount: Int
    /// A few of the apps with an update, sorted by name.
    var updateNames: [String]

    /// How many rows the largest widget can show.
    static let maxRefreshes = 4
    static let maxUpdateNames = 3

    static var fileURL: URL {
        // Inside the widget's sandbox NSHomeDirectory() is its container, so
        // the real home folder comes from the user database.
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/Preen/Widget", isDirectory: true)
            .appendingPathComponent("status.json")
    }

    static func load() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }

    /// Stable bytes for the same content, so unchanged data is not rewritten.
    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }
}
