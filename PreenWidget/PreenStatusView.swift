// SPDX-License-Identifier: GPL-3.0-or-later
import WidgetKit
import SwiftUI

struct PreenStatusView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    var body: some View {
        Group {
            if let snapshot = entry.snapshot {
                switch family {
                case .systemMedium: MediumStatusView(snapshot: snapshot, now: entry.date)
                default: SmallStatusView(snapshot: snapshot, now: entry.date)
                }
            } else {
                NoSnapshotView()
            }
        }
        .widgetURL(URL(string: "preen://library"))
    }
}

/// Header, the next two installs to run out, and the update count.
struct SmallStatusView: View {
    let snapshot: WidgetSnapshot
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader()
            if snapshot.refreshes.isEmpty {
                Text("Yenilenecek kurulum yok")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.refreshes.prefix(2)) { refresh in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(refresh.appName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        RefreshDetail(refresh: refresh, now: now)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    // "Stremio, iPhone · 3 gün" as one VoiceOver stop.
                    .accessibilityElement(children: .combine)
                }
            }
            Spacer(minLength: 0)
            UpdateLine(count: snapshot.updateCount)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Up to three installs on the left, the update count and names on the right.
struct MediumStatusView: View {
    let snapshot: WidgetSnapshot
    let now: Date

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                WidgetHeader()
                if snapshot.refreshes.isEmpty {
                    Text("Yenilenecek kurulum yok")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(snapshot.refreshes.prefix(3)) { refresh in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(refresh.appName)
                                    .font(.subheadline.weight(.semibold))
                                Text(refresh.deviceName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 4)
                            RemainingText(expiresAt: refresh.expiresAt, now: now)
                                .font(.caption.monospacedDigit())
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                Text("Güncellemeler")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                // The big number alone would be read as just "2".
                Text(snapshot.updateCount, format: .number)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(snapshot.updateCount > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .contentTransition(.numericText())
                    .accessibilityLabel(snapshot.updateCount > 0
                                        ? Text("\(snapshot.updateCount) güncelleme")
                                        : Text("Güncelleme yok"))
                ForEach(snapshot.updateNames, id: \.self) { name in
                    Text(name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(width: 96, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct WidgetHeader: View {
    var body: some View {
        Label("Preen", systemImage: "arrow.triangle.2.circlepath")
            .font(.headline)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(.primary)
            .symbolRenderingMode(.hierarchical)
    }
}

/// "iPhone · 3 gün", red once the signature has run out.
private struct RefreshDetail: View {
    let refresh: WidgetSnapshot.Refresh
    let now: Date

    var body: some View {
        Text(verbatim: "\(refresh.deviceName) · \(RemainingText.string(until: refresh.expiresAt, from: now))")
            .foregroundStyle(refresh.expiresAt <= now ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
    }
}

struct RemainingText: View {
    let expiresAt: Date
    let now: Date

    var body: some View {
        Text(verbatim: Self.string(until: expiresAt, from: now))
            .foregroundStyle(expiresAt <= now ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
    }

    /// Whole days left ("3 gün"), hours on the last day, "süresi doldu" after.
    static func string(until date: Date, from now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return String(localized: "süresi doldu") }
        if seconds < 86_400 {
            let hours = max(1, Int((seconds / 3_600).rounded(.up)))
            return String(localized: "\(hours) saat")
        }
        let days = Int(seconds / 86_400)
        return String(localized: "\(days) gün")
    }
}

private struct UpdateLine: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Label(String(localized: "\(count) güncelleme"), systemImage: "arrow.down.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.tint)
        } else {
            Label("Güncelleme yok", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Before Preen has written its first snapshot.
private struct NoSnapshotView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader()
            Spacer(minLength: 0)
            Text("Kurulumlar ve güncellemeler, Preen açıldığında burada görünür.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
