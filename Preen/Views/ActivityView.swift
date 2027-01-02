// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Toolbar button that shows download, signing and install progress in a
/// popover, like Safari's downloads button. It only appears while there are
/// jobs to show.
struct ActivityButton: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    private var running: [InstallJob] { model.jobs.filter { !$0.isFinished } }
    private var hasFailure: Bool { model.jobs.contains { $0.stage == .failed } }

    /// Average progress of the running jobs, for the ring around the icon.
    private var overallProgress: Double {
        guard !running.isEmpty else { return 1 }
        return running.map(\.progress).reduce(0, +) / Double(running.count)
    }

    var body: some View {
        @Bindable var router = router

        Button {
            router.isShowingActivity.toggle()
        } label: {
            Label {
                Text("Etkinlik")
            } icon: {
                Image(systemName: hasFailure && running.isEmpty
                      ? "exclamationmark.circle" : "arrow.down.circle")
                    .overlay {
                        if !running.isEmpty {
                            Circle()
                                .trim(from: 0, to: overallProgress)
                                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .padding(-3)
                        }
                    }
            }
        }
        .help("İndirmeler ve kurulumlar")
        // The ring is drawn only; VoiceOver hears the same average as a value.
        .accessibilityValue(running.isEmpty ? Text(verbatim: "")
                                            : Text(overallProgress, format: .percent.precision(.fractionLength(0))))
        .popover(isPresented: $router.isShowingActivity, arrowEdge: .bottom) {
            ActivityPopover()
        }
        .onAppear {
            // The button appears with the first job; show what started.
            // Wait one layout pass so the popover has an anchor in the toolbar.
            guard !model.jobs.isEmpty, !SnapshotMode.isActive else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                router.isShowingActivity = true
            }
        }
        .onChange(of: model.jobs.count) { old, new in
            // A newly started job opens the popover once, so the user sees
            // that something began.
            if new > old { router.isShowingActivity = true }
        }
    }
}

private struct ActivityPopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Etkinlik").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Temizle") { model.clearFinishedJobs() }
                    .controlSize(.small)
                    .disabled(!model.hasFinishedJobs)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.jobs) { job in
                        JobRow(job: job, onRemove: { model.removeJob(job) },
                               onCancel: { model.cancelJob(job) })
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        if job.id != model.jobs.last?.id { Divider().padding(.leading, 12) }
                    }
                }
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 340)
    }
}

/// One download, sign or install job with live progress. Finished jobs can be
/// removed, and the full message can be selected and copied.
struct JobRow: View {
    var job: InstallJob
    var onRemove: () -> Void = {}
    var onCancel: () -> Void = {}
    @Environment(AppModel.self) private var model

    private var symbol: String {
        switch job.stage {
        case .failed: return "exclamationmark.triangle.fill"
        case .done: return "checkmark.circle.fill"
        case .cancelled: return "xmark.circle"
        case .queued: return "clock"
        default: return "arrow.down.circle"
        }
    }

    private var tint: Color {
        switch job.stage {
        case .failed: return .red
        case .done: return .green
        default: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.title3)
                .accessibilityLabel(job.stage.label)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(job.appName).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(job.deviceName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !job.isFinished {
                    ProgressView(value: job.progress)
                        .controlSize(.small)
                        .accessibilityLabel(Text(job.appName))
                }
                ForEach(job.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(job.message)
                    .font(.subheadline)
                    .foregroundStyle(job.stage == .failed ? Color.red : Color.secondary)
                    .lineLimit(job.stage == .failed ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if job.stage == .failed { JobHelp(job: job) }
            }
            if job.isFinished {
                Button {
                    onRemove()
                } label: {
                    Label("Kaldır", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Bu kaydı listeden kaldır")
            } else {
                Button {
                    onCancel()
                } label: {
                    Label("Durdur", systemImage: "stop.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(job.stage == .queued ? "Sıradan çıkar" : "Durdur")
            }
        }
        .contextMenu {
            Button("Mesajı Kopyala") { copyToPasteboard("\(job.appName) · \(job.deviceName): \(job.message)") }
            if job.stage == .failed {
                Button("Raporu Kopyala") { Task { copyToPasteboard(await Diagnostics.report(on: job, in: model)) } }
            }
            if job.isFinished {
                Button("Listeden Kaldır", action: onRemove)
            } else {
                Button("Durdur", action: onCancel)
            }
        }
    }
}

/// Under a failed job: the one step that helps, and a report without
/// personal data.
private struct JobHelp: View {
    let job: InstallJob
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    var body: some View {
        // Longer languages need two lines.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { buttons }
            VStack(alignment: .leading, spacing: 4) { buttons }
        }
        .padding(.top, 2)
    }

    @ViewBuilder private var buttons: some View {
        if let action = job.problem?.action, action != .tryAgain || job.retry != nil {
            Button(title(of: action)) { perform(action) }
                .controlSize(.small)
                .disabled(action == .findUpdate && !AppUpdater.shared.canCheckForUpdates)
        }
        CopyReportButton { await Diagnostics.report(on: job, in: model) }
    }

    private func title(of action: JobProblem.Action) -> LocalizedStringKey {
        switch action {
        case .signIn: "Apple ID ile Giriş Yap…"
        case .findUpdate: "Güncelleme Ara…"
        case .tryAgain: "Yeniden Dene"
        case .openDevice: "Cihazı Göster"
        case .openCertificates: "Sertifikaları Göster"
        }
    }

    private func perform(_ action: JobProblem.Action) {
        if action != .tryAgain { router.isShowingActivity = false }
        switch action {
        case .signIn: router.present(.appleSignIn)
        case .findUpdate: AppUpdater.shared.checkForUpdates()
        case .tryAgain: job.retry?()
        case .openDevice:
            if let udid = job.targetUDID { router.deviceSelection = udid }
            router.show(.devices)
        case .openCertificates: router.show(.certificates)
        }
    }
}

/// Copies a problem report; the user decides where it goes.
struct CopyReportButton: View {
    let report: () async -> String
    @State private var isCopied = false

    var body: some View {
        Button(isCopied ? "Kopyalandı" : "Raporu Kopyala") {
            Task {
                copyToPasteboard(await report())
                isCopied = true
                try? await Task.sleep(for: .seconds(2))
                isCopied = false
            }
        }
        .buttonStyle(.link)
        .font(.subheadline)
        .help("Sürümleri ve hatanın teknik ayrıntılarını kopyalar. Hesap, cihaz ve uygulama adları çıkarılır.")
    }
}
