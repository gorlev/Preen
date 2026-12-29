// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// In the sheet of a new version: not this one.
struct SkipVersionButton: View {
    let app: ManagedApp
    let version: String
    let close: () -> Void
    @Environment(PhoneModel.self) private var model

    var body: some View {
        if model.sources.updates[app.id]?.version.version == version {
            Button("Bu Sürümü Atla") {
                close()
                model.skipUpdate(for: app.id)
            }
            .buttonStyle(TextButtonStyle(color: .muted))
        }
    }
}

/// On the page of an installed app: whether its new versions show, and the one
/// that is out or was skipped. Then the way to its page in the source.
struct UpdateChoiceRows: View {
    let app: ManagedApp
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if app.isPreen, let new = model.preenUpdate?.app {
            row("Yeni sürüm", version: new.release.version) { updateButton }
                .multilineTextAlignment(.leading)
                .padding(.top, 14)
        } else if model.offersUpdateChoices(for: app) {
            let showsUpdates = model.origin(of: app)?.ignoresUpdates != true
            VStack(spacing: 0) {
                Toggle("Güncellemeleri göster", isOn: Binding(
                    get: { showsUpdates },
                    set: { model.setIgnoresUpdates(!$0, for: app.id) }))
                    .padding(.vertical, 8)
                    .frame(minHeight: 46)
                if let update = model.sources.updates[app.id], app.isSignedHere {
                    Divider()
                    row("Yeni sürüm", version: update.version.version) { updateButton }
                } else if showsUpdates, let skipped = model.skippedVersion(of: app) {
                    Divider()
                    row("Atlanan sürüm", version: skipped) {
                        Button("Geri Al") { model.unskipUpdate(for: app.id) }
                    }
                }
                if let listing = model.storeListing(of: app) {
                    Divider()
                    Button {
                        close()
                        model.route = .store(listing.place)
                    } label: {
                        HStack(spacing: 8) {
                            FactRow(title: "Kaynak", value: listing.source.name)
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                                .accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressedStyle())
                    .accessibilityHint(Text("Kaynaktaki sayfasını açar."))
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.top, 14)
        }
    }

    private var updateButton: some View {
        Button("Güncelle") {
            close()
            model.offerUpdate(for: app.id)
        }
        .disabled(model.isBusy)
    }

    private func row(_ title: LocalizedStringKey, version: String,
                     @ViewBuilder button: () -> some View) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(verbatim: version).font(.subheadline).foregroundStyle(Color.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            button()
                .buttonStyle(TextButtonStyle())
                // Its padding would push the word away from the edge.
                .padding(.horizontal, -12)
        }
        .padding(.vertical, 8)
    }
}
