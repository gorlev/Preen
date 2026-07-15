// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

enum SidebarSection: String, CaseIterable, Identifiable {
    case library, browse, certificates, devices

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: return String(localized: "Kütüphane")
        case .browse: return String(localized: "Kaynaklar")
        case .certificates: return String(localized: "Sertifikalar")
        case .devices: return String(localized: "Cihazlar")
        }
    }

    var symbol: String {
        switch self {
        case .library: return "square.stack.3d.up.fill"
        case .browse: return "shippingbox.fill"
        case .certificates: return "checkmark.seal.fill"
        case .devices: return "iphone.gen3"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarSection? = .library
    @State private var urlSourceMessage: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Preen") {
                    ForEach(SidebarSection.allCases) { section in
                        Label(section.title, systemImage: section.symbol)
                            .tag(section)
                    }
                }
                if !model.jobs.isEmpty {
                    Section {
                        ForEach(model.jobs) { job in
                            JobRow(job: job) { model.removeJob(job) }
                        }
                    } header: {
                        HStack {
                            Text("Etkinlik")
                            Spacer()
                            if model.hasFinishedJobs {
                                Button("Temizle") { model.clearFinishedJobs() }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            NavigationStack {
                switch selection ?? .library {
                case .library: LibraryView()
                case .browse: SourcesView()
                case .certificates: CertificatesView()
                case .devices: DevicesView()
                }
            }
        }
        .task {
            await model.bootstrapSources()
            await model.refreshDevices()
        }
        .onOpenURL { handleIncoming($0) }
        .alert("Kaynak", isPresented: Binding(
            get: { urlSourceMessage != nil }, set: { if !$0 { urlSourceMessage = nil } })) {
            Button("Tamam", role: .cancel) { urlSourceMessage = nil }
        } message: { Text(urlSourceMessage ?? "") }
    }

    /// Handles `preen://source?url=…` / `altstore://source?url=…` deep links by
    /// adding the referenced AltStore source.
    private func handleIncoming(_ url: URL) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let sourceURL = comps.queryItems?.first(where: { $0.name == "url" })?.value,
              !sourceURL.isEmpty else { return }
        selection = .browse
        Task {
            do {
                try await model.addSource(urlString: sourceURL)
                urlSourceMessage = String(localized: "Kaynak eklendi.")
            } catch {
                urlSourceMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// Compact live-progress row shown in the sidebar while a job runs. Finished
/// jobs can be removed, and the full message is available via tooltip / copy.
struct JobRow: View {
    var job: InstallJob
    var onRemove: () -> Void = {}

    private var detail: String { "\(job.message) · \(job.deviceName)" }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: job.stage == .failed ? "exclamationmark.triangle.fill"
                          : job.isFinished ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(job.stage == .failed ? .red : job.isFinished ? .green : .accentColor)
                        .font(.caption)
                    Text(job.appName).font(.caption).fontWeight(.medium).lineLimit(1)
                }
                if !job.isFinished {
                    ProgressView(value: job.progress).controlSize(.small)
                }
                // Failed jobs show more of the message; hover/copy reveals all.
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(job.stage == .failed ? .red : .secondary)
                    .lineLimit(job.stage == .failed ? 4 : 1)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if job.isFinished {
                Button {
                    onRemove()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Bu kaydı kaldır")
            }
        }
        .padding(.vertical, 2)
        .help(detail)
        .contextMenu {
            Button("Mesajı Kopyala", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(detail, forType: .string)
            }
            if job.isFinished {
                Button("Kaldır", systemImage: "trash", role: .destructive, action: onRemove)
            }
        }
    }
}
