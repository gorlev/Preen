// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var importing = false
    @State private var installTarget: InstallTarget?
    @State private var errorText: String?

    private var filtered: [LibraryApp] {
        guard !query.isEmpty else { return model.library }
        return model.library.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
            $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let warning = model.certificateWarning {
                WarningBanner(text: warning)
            }
            content
        }
        .navigationTitle("Kütüphane")
        .searchable(text: $query, prompt: "Uygulama ara")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("IPA İçe Aktar", systemImage: "square.and.arrow.down") { importing = true }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.ipaType]) { result in
            if case .success(let url) = result { importIPA(url) }
        }
        .alert("IPA içe aktarılamadı", isPresented: Binding(
            get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("Tamam", role: .cancel) { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
        .sheet(item: $installTarget) { target in InstallSheet(target: target) }
    }

    @ViewBuilder private var content: some View {
        Group {
            if model.library.isEmpty {
                EmptyStateView(
                    symbol: "square.stack.3d.up.slash",
                    title: "Kütüphane boş",
                    message: "Bir kaynaktan uygulama indir ya da elindeki bir .ipa dosyasını içe aktar.",
                    actionTitle: "IPA İçe Aktar",
                    action: { importing = true }
                )
            } else {
                List {
                    ForEach(filtered) { app in
                        LibraryRow(app: app, onInstall: { installTarget = .local(app) },
                                   onDelete: { model.removeLibraryApp(app) })
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func importIPA(_ url: URL) {
        Task {
            do { try await model.importIPA(from: url) }
            catch { errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }
}

struct LibraryRow: View {
    let app: LibraryApp
    var onInstall: () -> Void = {}
    var onDelete: () -> Void = {}

    private var stateColor: Color {
        switch app.state {
        case .downloaded: return .blue
        case .signed: return .orange
        case .installed: return .green
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).fontWeight(.semibold)
                Text("\(app.developerName) · \(app.bundleIdentifier)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Badge(text: "v\(app.version)", color: .secondary)
                    Badge(text: formatBytes(app.sizeBytes), color: .secondary)
                    if let cert = app.signedWithCertificate {
                        Badge(text: cert, systemImage: "checkmark.seal", color: .accentColor)
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                Badge(text: app.state.label, systemImage: app.state.symbol, color: stateColor)
                Menu {
                    Button("Cihaza Kur", systemImage: "square.and.arrow.down", action: onInstall)
                    Divider()
                    Button("Kaldır", systemImage: "trash", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(.vertical, 6)
    }
}
