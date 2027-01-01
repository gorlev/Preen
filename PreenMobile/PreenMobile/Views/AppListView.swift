// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One app: icon, name and the time left.
struct AppRow: View {
    let entry: HomePlan.Entry
    let open: (ManagedApp) -> Void
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var iconSize = 48

    var body: some View {
        switch entry {
        case .new(let app):
            content(icon: AppIcon(incoming: app, model: model, size: min(iconSize, 72)), name: app.title) { ProgressView() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: [app.title, stage].compactMap { $0 }.joined(separator: ", ")))
        case .app(let app):
            Button { open(app) } label: {
                content(icon: AppIcon(app: app, model: model, size: min(iconSize, 72)), name: app.name) { trailing(app) }
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(Text(verbatim: spoken(app)))
            // The label hides the button inside the row.
            .accessibilityActions {
                if canUpdate(app), !model.isBusy { Button("Güncelle") { model.offerUpdate(for: app.id) } }
            }
        }
    }

    private func content(icon: AppIcon, name: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .font(.body.weight(.medium))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                subtitle
                if typeSize.isAccessibilitySize, case .app(let app) = entry { updateButton(app).padding(.top, 4) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            trailing()
        }
        .frame(minHeight: 48)
        .contentShape(.rect)
        .alignmentGuide(.listRowSeparatorLeading) { _ in min(iconSize, 72) + 14 }
    }

    // MARK: Below the name

    @ViewBuilder private var subtitle: some View {
        Group {
            if let stage {
                Text(verbatim: stage).foregroundStyle(Color.muted)
            } else if case .app(let app) = entry {
                if case .failed = model.statuses[app.id] {
                    Text("Yenilenemedi").foregroundStyle(Color.warn)
                } else if app.isPreen, let version = model.updatedPreen {
                    Text("\(version) sürümüne güncellendi").foregroundStyle(Color.accentColor)
                } else if app.isPreen, let update = model.preenUpdate {
                    Text(verbatim: update.summary).foregroundStyle(Color.accentColor)
                } else if model.isUnconfirmed(app) {
                    Text("Kurulum doğrulanmadı").foregroundStyle(Color.muted)
                } else if let update = model.sources.updates[app.id] {
                    Text("\(update.version.version) sürümü çıktı").foregroundStyle(Color.accentColor)
                    // The button takes the place of the time left.
                    if isUrgent(app), app.isSignedHere, !typeSize.isAccessibilitySize { timeLeft(app) }
                } else if let source = app.renewal.source(isUrgent: isUrgent(app)) {
                    Text(verbatim: source).foregroundStyle(Color.muted)
                }
                if typeSize.isAccessibilitySize { timeLeft(app) }
            }
        }
        .font(.footnote)
    }

    private func isUrgent(_ app: ManagedApp) -> Bool {
        app.daysLeft(at: model.now()).map { $0 <= ExpiryReminders.leadDays[0] } ?? false
    }

    /// How far the install of this app is.
    private var stage: String? {
        guard let installation = model.installation else { return nil }
        guard installation.app.id == entry.id || installation.app.replaces == entry.id else { return nil }
        return installation.stage.text
    }

    // MARK: At the end

    @ViewBuilder private func trailing(_ app: ManagedApp) -> some View {
        if stage != nil || model.statuses[app.id] == .renewing {
            ProgressView()
        } else {
            HStack(spacing: 8) {
                if model.statuses[app.id] == .renewed {
                    Image(systemName: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
                // Both go below the name in very large text.
                if !typeSize.isAccessibilitySize {
                    if canUpdate(app) { updateButton(app) } else { timeLeft(app).font(.body) }
                }
            }
        }
    }

    private func canUpdate(_ app: ManagedApp) -> Bool {
        stage == nil && model.statuses[app.id] != .renewing && model.updatableApps.contains { $0.id == app.id }
    }

    @ViewBuilder private func updateButton(_ app: ManagedApp) -> some View {
        if canUpdate(app) {
            Button("Güncelle") { model.offerUpdate(for: app.id) }
                .buttonStyle(PillButtonStyle(isOnFill: true))
                .disabled(model.isBusy)
        }
    }

    private func timeLeft(_ app: ManagedApp) -> some View {
        let days = app.daysLeft(at: model.now())
        return Group {
            switch days {
            case (..<0)?: Text("Süresi doldu")
            case 0?: Text("Bugün")
            case 1?: Text("Yarın")
            case let days?: Text("\(days) gün")
            case nil: Text("Tarih yok")
            }
        }
        .monospacedDigit()
        .foregroundStyle(days.map { $0 <= 1 } == true ? Color.warn : .muted)
        .fixedSize()
    }

    // MARK: VoiceOver

    private func spoken(_ app: ManagedApp) -> String {
        var parts = [app.name]
        switch (app.daysLeft(at: model.now()), app.expiresAt) {
        case (.some(..<0), _): parts.append(String(localized: "Süresi doldu"))
        case (0, _): parts.append(String(localized: "Bugün kapanacak"))
        case (1, _): parts.append(String(localized: "Yarın kapanacak"))
        case (_, let date?): parts.append(String(localized: "Kapanış: \(DayText.long(date))"))
        default: parts.append(String(localized: "Tarih yok"))
        }
        if let source = app.renewal.source(isUrgent: isUrgent(app)) { parts.append(source) }
        if model.isUnconfirmed(app) { parts.append(String(localized: "Kurulum doğrulanmadı")) }
        if let update = model.sources.updates[app.id] {
            parts.append(String(localized: "\(update.version.version) sürümü çıktı"))
        }
        if app.isPreen, let version = model.updatedPreen { parts.append(String(localized: "\(version) sürümüne güncellendi")) }
        if app.isPreen, let update = model.preenUpdate { parts.append(update.summary) }
        switch model.statuses[app.id] {
        case .waiting: parts.append(String(localized: "Sırada"))
        case .renewing: parts.append(String(localized: "Yenileniyor"))
        case .renewed: parts.append(String(localized: "Yenilendi"))
        case .failed: parts.append(String(localized: "Yenilenemedi"))
        case nil: break
        }
        if let stage { parts.append(stage) }
        return parts.joined(separator: ", ")
    }
}

private extension PreenUpdate {
    var summary: String {
        switch self {
        case .onMac: String(localized: "Yeni sürüm Mac'inizde hazır")
        case .here(let new): String(localized: "\(new.release.version) sürümü çıktı")
        case .published(let version): String(localized: "\(version) sürümü çıktı")
        }
    }
}

private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
    }
}

private extension ManagedApp.Renewal {
    /// Where a renewal has to come from, when not from this phone. A new
    /// profile is worth a word only once the old one is about to run out.
    func source(isUrgent: Bool) -> String? {
        switch self {
        case .here: nil
        case .needsProfile, .needsCertificate: isUrgent ? String(localized: "Yeni profil gerekiyor") : nil
        case .otherAccount: String(localized: "Başka hesapla imzalı")
        case .onMac: String(localized: "Mac'ten yenilenir")
        }
    }
}

extension Installation.Stage {
    var text: String {
        switch self {
        case .downloading(let part?):
            String(localized: "İndiriliyor, \(part.formatted(.percent.precision(.fractionLength(0)).locale(DayText.locale)))")
        case .downloading(nil): String(localized: "İndiriliyor")
        case .connecting: String(localized: "Apple TV'ye bağlanılıyor")
        case .signing: String(localized: "İmzalanıyor")
        case .confirming: String(localized: "Onayınız bekleniyor")
        case .installing: String(localized: "Kuruluyor")
        case .closing: String(localized: "Preen kapanıyor")
        }
    }
}
