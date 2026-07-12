// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    private var filtered: [LibraryApp] {
        guard !query.isEmpty else { return model.library }
        return model.library.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
            $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        Group {
            if model.library.isEmpty {
                EmptyStateView(
                    symbol: "square.stack.3d.up.slash",
                    title: "Kütüphane boş",
                    message: "Bir kaynaktan uygulama indirip imzaladığında burada görünür."
                )
            } else {
                List {
                    ForEach(filtered) { app in
                        LibraryRow(app: app)
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Kütüphane")
        .searchable(text: $query, prompt: "Uygulama ara")
    }
}

struct LibraryRow: View {
    let app: LibraryApp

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
                    Button("Yeniden İmzala", systemImage: "signature") {}
                    Button("Cihaza Kur", systemImage: "square.and.arrow.down") {}
                    Divider()
                    Button("Kaldır", systemImage: "trash", role: .destructive) {}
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
