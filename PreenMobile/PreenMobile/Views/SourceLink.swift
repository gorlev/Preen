// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A link on a web page asked for a source: asks, adds it and opens it.
struct SourceLink: ViewModifier {
    @Binding var address: String?
    /// Whether nothing else is open that hides the question.
    let isFree: Bool
    let open: (URL) -> Void
    @Environment(PhoneModel.self) private var model
    @State private var isAdding = false
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .overlay {
                if isAdding {
                    ProgressView("Kaynak ekleniyor")
                        .padding(24)
                        .background(.regularMaterial, in: .rect(cornerRadius: 20))
                }
            }
            .alert("Kaynak eklensin mi?", isPresented: Binding(get: { address != nil && isFree }, set: { if !$0 { address = nil } }),
                   presenting: address) { address in
                Button("Vazgeç", role: .cancel) {}
                Button("Ekle") { Task { await add(address) } }
            } message: { address in
                Text(verbatim: address)
            }
            .alert("Kaynak eklenemedi", isPresented: Binding(get: { failure != nil && isFree }, set: { if !$0 { failure = nil } })) {
                Button("Tamam") {}
            } message: {
                Text(verbatim: failure ?? "")
            }
    }

    private func add(_ address: String) async {
        isAdding = true
        defer { isAdding = false }
        do {
            try await model.sources.add(address)
            model.findUpdates()
            Task { await model.identifyBuilds() }
        } catch SourceAddressError.duplicate {
            // It is here already, so it only opens.
        } catch {
            failure = error.localizedDescription
            return
        }
        if let url = model.sources.source(at: address) { open(url) }
    }
}
