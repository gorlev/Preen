// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct AddSourceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var urlString = ""
    @State private var isLoading = false
    @State private var errorText: String?

    private let suggestions: [(name: String, url: String)] = [
        ("AltStore", "https://apps.altstore.io"),
        ("UTM", "https://alt.getutm.app"),
        ("PoomSmart (tweak)", "https://poomsmart.github.io/repo/")
    ]

    private var trimmed: String { urlString.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isValid: Bool {
        guard let url = URL(string: trimmed) else { return false }
        return (url.scheme == "https" || url.scheme == "http") && url.host != nil
    }

    private var existingURLs: Set<String> {
        Set(model.sources.map(\.sourceURL.absoluteString) + model.tweakRepos.map(\.url.absoluteString))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Kaynak adresi", text: $urlString,
                              prompt: Text(verbatim: "https://example.com/source.json"))
                        .disabled(isLoading)
                        .onSubmit { if isValid { add() } }
                } header: {
                    Text("Kaynak Ekle")
                } footer: {
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Text("AltStore uyumlu bir JSON kaynağının ya da bir tweak deposunun (Cydia, Sileo) adresini girin.")
                    }
                }

                Section("Öneriler") {
                    ForEach(suggestions, id: \.url) { suggestion in
                        LabeledContent {
                            if existingURLs.contains(suggestion.url) {
                                Text("Eklendi").foregroundStyle(.secondary)
                            } else {
                                Button("Kullan") { urlString = suggestion.url }
                                    .disabled(isLoading)
                            }
                        } label: {
                            Text(suggestion.name)
                            Text(suggestion.url)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent()

            HStack {
                if isLoading {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Kaynak yükleniyor…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                Button("Vazgeç") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Ekle") { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid || isLoading)
            }
            .padding(20)
        }
        .frame(width: 480)
        .noInitialFocus()
    }

    private func add() {
        errorText = nil
        isLoading = true
        Task {
            do {
                let added = try await model.addSource(urlString: trimmed)
                isLoading = false
                switch added {
                case .apps(let url): router.show(.source(url))
                case .tweaks(let url): router.show(.tweaks(url))
                }
                dismiss()
            } catch {
                errorText = describe(error)
                isLoading = false
            }
        }
    }
}
