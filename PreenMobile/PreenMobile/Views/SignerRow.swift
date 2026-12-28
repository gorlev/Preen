// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What an app will be signed with: a choice when there are several, a fact
/// when it is a certificate, nothing for the Apple ID alone.
struct SignerRow: View {
    let app: IncomingApp
    @Environment(PhoneModel.self) private var model

    static func isShown(for app: IncomingApp, in model: PhoneModel) -> Bool {
        let choices = model.signingChoices(for: app)
        return choices.count > 1 || choices.first != .appleID
    }

    var body: some View {
        let choices = model.signingChoices(for: app)
        let current = app.signer ?? .appleID
        if choices.count > 1 {
            Menu {
                Picker("İmzalayan", selection: Binding(get: { current }, set: { model.choose($0) })) {
                    ForEach(choices, id: \.self) { Text(verbatim: model.title(of: $0)).tag($0) }
                }
            } label: {
                HStack(spacing: 6) {
                    FactRow(title: "İmzalayan", value: model.title(of: current))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Color.muted)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(model.isBusy)
            .accessibilityLabel(Text("İmzalayan"))
            .accessibilityValue(Text(verbatim: model.title(of: current)))
        } else if current != .appleID {
            FactRow(title: "İmzalayan", value: model.title(of: current))
        }
    }
}
