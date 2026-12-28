// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A problem in plain words, with the technical text behind "Ayrıntılar".
struct ProblemNote: View {
    let problem: PhoneProblem
    var showsDetails = true
    @Environment(\.multilineTextAlignment) private var alignment
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: alignment == .center ? .center : .leading, spacing: 4) {
            Text(problem.message)
                .fixedSize(horizontal: false, vertical: true)
            if problem.kind == .localNetworkDenied {
                Button("Ayarlar'ı Aç") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    .buttonStyle(TextButtonStyle())
                    .padding(.horizontal, -12)
            }
            if showsDetails, let details = problem.details, !details.isEmpty { TechnicalDetails(text: details) }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
    }
}

struct TechnicalDetails: View {
    let text: String

    var body: some View {
        DisclosureGroup("Ayrıntılar") {
            Text(verbatim: text)
                .font(.footnote.monospaced())
                .foregroundStyle(Color.muted)
                .textSelection(.enabled)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        }
        .disclosureGroupStyle(QuietDisclosure())
    }
}

/// Like the system's, without its accent color, tall enough to touch, and in
/// the middle where the text is.
struct QuietDisclosure: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View { Parts(configuration: configuration) }

    private struct Parts: View {
        let configuration: Configuration
        @Environment(\.multilineTextAlignment) private var alignment

        var body: some View {
            let isCentered = alignment == .center
            VStack(alignment: isCentered ? .center : .leading, spacing: 0) { parts }
                .frame(maxWidth: .infinity, alignment: isCentered ? .center : .leading)
        }

        @ViewBuilder private var parts: some View {
            Button {
                withAnimation { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    configuration.label
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                }
                .font(.subheadline)
                .foregroundStyle(Color.muted)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? Text("Açık") : Text("Kapalı"))
            if configuration.isExpanded { configuration.content }
        }
    }
}

/// Below the status: how the last run ended, or why the dates may be old.
struct HomeNotes: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        Group {
            if model.activity == .renewing {
                if model.progress?.current == nil { Text("Hazırlanıyor…") }
            } else if let summary = model.summary, summary.failed > 0 || summary.problem != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if summary.failed > 0 { Text("\(summary.failed) uygulama yenilenemedi") }
                    if let problem = summary.problem { ProblemNote(problem: problem) }
                }
            } else if let problem = model.problem {
                ProblemNote(problem: problem)
            } else if model.isOnWiFi == false, model.activity == .idle, !model.renewableApps.isEmpty {
                Text("Yenilemek için bir Wi-Fi ağına bağlanın.")
            }
        }
        .font(.subheadline)
        .foregroundStyle(Color.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .onChange(of: model.summary) { _, summary in
            // The check marks say it to the eye.
            guard let renewed = summary?.renewed, renewed > 0 else { return }
            AccessibilityNotification.Announcement(String(localized: "\(renewed) uygulama yenilendi")).post()
        }
    }
}

/// Offers reminders once there is something to be reminded of.
struct ReminderOffer: View {
    @Environment(PhoneModel.self) private var model

    static func isShown(in model: PhoneModel) -> Bool {
        model.state?.remindersEnabled == nil && (!model.isBusy || model.activity == .reading)
            && model.apps.contains { $0.expiresAt != nil }
    }

    var body: some View {
        if Self.isShown(in: model) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Uygulamalar kapanmadan önce haber verilsin mi?")
                    .foregroundStyle(Color.muted)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { buttons }
                    VStack(alignment: .leading, spacing: 0) { buttons }
                }
                .padding(.leading, -12)
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Bildirimleri Aç") { Task { await model.setReminders(true) } }
            .buttonStyle(TextButtonStyle())
        Button("Şimdi Değil") { Task { await model.setReminders(false) } }
            .buttonStyle(TextButtonStyle(color: .muted))
    }
}
