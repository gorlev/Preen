// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import WidgetKit

/// Keeps the widget's snapshot (WidgetSnapshot.swift) in step with the
/// install records and available updates.
extension AppModel {

    /// Writes the snapshot and asks WidgetKit to redraw, only when the
    /// content changed: WidgetKit budgets reloads, and most calls (the
    /// periodic check, unrelated record edits) change nothing it shows.
    func publishWidgetSnapshot() {
        guard persistsRecords else { return }
        let refreshes = upcomingRefreshes.prefix(WidgetSnapshot.maxRefreshes).compactMap { record in
            record.expiresAt.map {
                WidgetSnapshot.Refresh(id: record.id, appName: record.appName,
                                       deviceName: record.deviceName, expiresAt: $0)
            }
        }
        let names = availableUpdates.values.map(\.app.name)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let snapshot = WidgetSnapshot(refreshes: refreshes, updateCount: availableUpdates.count,
                                      updateNames: Array(names.prefix(WidgetSnapshot.maxUpdateNames)))
        guard let data = snapshot.encoded() else { return }

        let url = WidgetSnapshot.fileURL
        if (try? Data(contentsOf: url)) == data { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
