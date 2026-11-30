// SPDX-License-Identifier: GPL-3.0-or-later
import WidgetKit
import SwiftUI

/// The desktop and Notification Center widget: which installs run out next
/// and how many Library apps have an update. It only reads the snapshot
/// Preen writes (WidgetSnapshot.swift); Preen reloads the timeline whenever
/// that snapshot changes.
@main
struct PreenWidgetBundle: WidgetBundle {
    var body: some Widget {
        PreenStatusWidget()
    }
}

struct PreenStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PreenStatus", provider: StatusProvider()) { entry in
            PreenStatusView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Preen")
        .description("Süresi dolmak üzere olan kurulumları ve güncellemeleri gösterir.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct StatusEntry: TimelineEntry {
    let date: Date
    /// Nil until Preen has run once with the widget.
    let snapshot: WidgetSnapshot?
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: .now, snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        // The gallery shows sample rows until Preen has written real ones.
        let snapshot = WidgetSnapshot.load() ?? (context.isPreview ? .sample : nil)
        completion(StatusEntry(date: .now, snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let snapshot = WidgetSnapshot.load()
        let now = Date()
        // Remaining time is shown in whole hours and days, so an entry per
        // hour keeps it right while Preen is not running to reload us.
        let entries = (0..<12).map {
            StatusEntry(date: now.addingTimeInterval(TimeInterval($0) * 3_600), snapshot: snapshot)
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

extension WidgetSnapshot {
    static var sample: WidgetSnapshot {
        let now = Date()
        return WidgetSnapshot(
            refreshes: [
                Refresh(id: UUID(), appName: "Stremio", deviceName: "iPhone",
                        expiresAt: now.addingTimeInterval(3 * 86_400 + 3_600)),
                Refresh(id: UUID(), appName: "Delta", deviceName: "iPad",
                        expiresAt: now.addingTimeInterval(5 * 86_400 + 3_600)),
                Refresh(id: UUID(), appName: "Provenance", deviceName: "Apple TV",
                        expiresAt: now.addingTimeInterval(6 * 86_400 + 3_600))
            ],
            updateCount: 2,
            updateNames: ["Delta", "UTM"])
    }
}
