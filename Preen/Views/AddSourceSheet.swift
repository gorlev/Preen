// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct AddSourceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var urlString = ""

    private let suggestions: [(String, String)] = [
        ("AltStore Resmî", "https://apps.altstore.io"),
        ("SideStore", "https://community-apps.sidestore.io/sidecommunity.json")
    ]

    private var isValid: Bool {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)) else { return false }
        return url.scheme?.hasPrefix("http") == true && url.host != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox.fill")
                    .font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text("Kaynak Ekle").font(.headline)
                    Text("AltStore uyumlu bir JSON kaynağının adresini gir.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                TextField("https://ornek.com/kaynak.json", text: $urlString)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if isValid { add() } }

                Text("Öneriler").font(.caption).foregroundStyle(.secondary)
                ForEach(suggestions, id: \.1) { name, url in
                    Button {
                        urlString = url
                    } label: {
                        HStack {
                            Image(systemName: "link").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(name).fontWeight(.medium)
                                Text(url).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)

            Divider()

            HStack {
                Spacer()
                Button("İptal") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ekle") { add() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValid)
            }
            .padding(20)
        }
        .frame(width: 460)
    }

    private func add() {
        model.addSource(urlString: urlString)
        dismiss()
    }
}
