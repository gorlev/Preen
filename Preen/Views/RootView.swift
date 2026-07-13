// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case library, browse, certificates, devices

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: return "Kütüphane"
        case .browse: return "Kaynaklar"
        case .certificates: return "Sertifikalar"
        case .devices: return "Cihazlar"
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
                    Section("Etkinlik") {
                        ForEach(model.jobs) { job in
                            JobRow(job: job)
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
    }
}

/// Compact live-progress row shown in the sidebar while a job runs.
struct JobRow: View {
    var job: InstallJob

    var body: some View {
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
            Text("\(job.message) · \(job.deviceName)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}
