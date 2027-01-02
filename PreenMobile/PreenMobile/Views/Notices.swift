// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A problem in plain words, with the one step that helps and the technical
/// text behind "Ayrıntılar".
struct ProblemNote: View {
    let problem: PhoneProblem
    var showsDetails = true
    /// Steps that are right next to it already.
    var hides: Set<ProblemAction> = []
    /// Repeats what failed, where no other button does.
    var retry: (() -> Void)?
    @Environment(\.multilineTextAlignment) private var alignment

    private var action: ProblemAction? {
        problem.action.flatMap { hides.contains($0) || $0 == .tryAgain && retry == nil ? nil : $0 }
    }

    var body: some View {
        VStack(alignment: alignment == .center ? .center : .leading, spacing: 4) {
            Text(problem.message)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                ProblemButton(action: action, retry: retry)
                    .buttonStyle(TextButtonStyle())
                    .padding(.horizontal, -12)
            }
            if showsDetails, let details = problem.technicalText { TechnicalDetails(text: details, problem: problem) }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
    }
}

/// Carries out what helps with a problem.
struct ProblemButton: View {
    let action: ProblemAction
    var retry: (() -> Void)?
    @Environment(PhoneModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var isSearching = false
    @State private var found: PhoneModel.PreenSearch?

    var body: some View {
        if let note {
            Text(verbatim: note)
                .font(.subheadline)
                .foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
        } else {
            Button(action: perform) {
                if isSearching { ProgressView().accessibilityLabel(title) } else { title }
            }
            .disabled(isSearching || action == .signIn && model.isBusy)
        }
    }

    private var title: Text {
        switch action {
        case .openSystemSettings: Text("Ayarlar'ı Aç")
        case .signIn: Text("Giriş Yap")
        case .findUpdate: Text("Preen Güncellemesi Ara")
        case .tryAgain: Text("Yeniden Dene")
        case .openApps: Text("Uygulamaları Göster")
        case .openCertificates: Text("Sertifikaları Göster")
        case .openAppleTVs: Text("Apple TV Ayarlarını Göster")
        }
    }

    /// What the search for an update ended with, in the button's place.
    private var note: String? {
        switch found {
        case .onlyOnMac(let version): String(localized: "Preen \(version) çıktı. Mac'teki Preen'den kurun.")
        case .upToDate: String(localized: "Preen güncel.")
        case .noAnswer: String(localized: "Güncelleme olup olmadığı öğrenilemedi.")
        case .found, nil: nil
        }
    }

    private func perform() {
        switch action {
        case .openSystemSettings: openURL(URL(string: UIApplication.openSettingsURLString)!)
        case .signIn:
            model.installProblem = nil
            Task { await model.openSignIn() }
        case .findUpdate:
            isSearching = true
            Task {
                found = await model.findPreenUpdate()
                isSearching = false
            }
        case .tryAgain: retry?()
        case .openApps: model.open(.apps)
        case .openCertificates: model.open(.certificates)
        case .openAppleTVs: model.open(.appleTVs)
        }
    }
}

struct TechnicalDetails: View {
    let text: String
    /// With it, the user can share a report.
    var problem: PhoneProblem?

    var body: some View {
        DisclosureGroup("Ayrıntılar", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: text)
                    .font(.footnote.monospaced())
                    .foregroundStyle(Color.muted)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                if let problem { ReportLink(problem: problem) }
            }
        }
        .disclosureGroupStyle(QuietDisclosure())
    }

    #if DEBUG
    @State private var isExpanded = SampleScreen.requested == .problemdetails
    #else
    @State private var isExpanded = false
    #endif
}

/// Hands the report to the share sheet, which shows it first.
struct ReportLink: View {
    let problem: PhoneProblem
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let report = model.report(on: problem).text
        ShareLink(item: report, preview: SharePreview(Text(verbatim: report))) {
            Label("Raporu Paylaş", systemImage: "square.and.arrow.up").font(.subheadline)
        }
        .buttonStyle(TextButtonStyle())
        .padding(.leading, -12)
        .accessibilityHint(Text("Hesap, cihaz ve uygulama adları çıkarılır."))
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
                ProblemNote(problem: problem) { Task { await model.refresh() } }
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
