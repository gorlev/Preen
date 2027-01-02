// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Whether an app that is installed already goes in next to itself: a switch
/// for the second copy, and a choice once there are several to update.
struct CopyRow: View {
    let app: IncomingApp
    @Environment(PhoneModel.self) private var model

    static func isShown(for app: IncomingApp, in model: PhoneModel) -> Bool { model.offersCopy(of: app) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let copies = model.copies(of: app)
            if copies.isEmpty { toggle } else { menu(copies) }
            if app.installsCopy {
                Text("Verileri ve oturumu ayrı olur. Bazı uygulamalar kopya olarak çalışmaz.")
                    .font(.footnote)
                    .foregroundStyle(Color.muted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(model.isBusy)
    }

    private var place: Binding<PhoneModel.Place> {
        Binding(get: { model.place(of: app) }, set: { model.choose($0) })
    }

    private var toggle: some View {
        Toggle("İkinci kopya olarak kur", isOn: Binding(get: { app.installsCopy }, set: { model.choose($0 ? .newCopy : .first) }))
            .tint(.accentColor)
            .multilineTextAlignment(.leading)
            .frame(minHeight: 46)
    }

    private func menu(_ copies: [ManagedApp]) -> some View {
        Menu {
            Picker("Kopya", selection: place) {
                Text(verbatim: app.name).tag(PhoneModel.Place.first)
                ForEach(copies) { Text(verbatim: $0.name).tag(PhoneModel.Place.copy($0.id)) }
                Text("Yeni Kopya").tag(PhoneModel.Place.newCopy)
            }
        } label: {
            HStack(spacing: 6) {
                FactRow(title: "Kopya", value: title(copies))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.muted)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Kopya"))
        .accessibilityValue(Text(verbatim: title(copies)))
    }

    private func title(_ copies: [ManagedApp]) -> String {
        switch model.place(of: app) {
        case .first: app.name
        case .copy(let id): copies.first { $0.id == id }?.name ?? app.name
        case .newCopy: String(localized: "Yeni Kopya")
        }
    }
}
