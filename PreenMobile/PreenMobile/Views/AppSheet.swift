// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One installed app: how long it opens, and what can be done with it.
struct AppSheet: View {
    let id: ManagedApp.ID
    let close: () -> Void
    @Environment(PhoneModel.self) private var model

    var body: some View {
        if let app = model.apps.first(where: { $0.id == id }) {
            FittedSheet(icon: AppIcon(app: app, model: model, size: 92), close: close) {
                SheetText(title: Text(verbatim: app.name), text: lifetime(app))
                if let note = note(app) {
                    note.font(.subheadline).foregroundStyle(Color.muted).padding(.top, 10)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let failure {
                    ProblemNote(problem: failure, showsDetails: false).font(.subheadline).foregroundStyle(Color.warn).padding(.top, 14)
                }
                UpdateChoiceRows(app: app, close: close)
                AppFacts(app: app, problem: failure)
            } actions: {
                ButtonPair {
                    if OpenButton.isShown(for: app, at: model.now()) { OpenButton(app: app, look: .quiet) }
                    if app.isRenewable {
                        Button {
                            close()
                            Task { await model.renew(only: id) }
                        } label: {
                            if model.statuses[id] == .renewing { ProgressView() } else { Text("Yenile") }
                        }
                        .buttonStyle(MainButtonStyle())
                        .disabled(model.isBusy)
                    }
                }
                RemoveButton(app: app, close: close)
            }
        } else {
            FittedSheet(close: close) {
                SheetText(title: Text("Uygulama Kaldırılmış"))
            } actions: {}
        }
    }

    private var failure: PhoneProblem? {
        if case .failed(let problem) = model.statuses[id] { problem } else { nil }
    }

    private func lifetime(_ app: ManagedApp) -> Text {
        guard let date = app.expiresAt else { return Text("Tarih yok") }
        return date > model.now() ? Text("\(DayText.full(date)) tarihine kadar açılır.")
            : Text("Süresi \(DayText.full(date)) tarihinde doldu.")
    }

    private func note(_ app: ManagedApp) -> Text? {
        if app.isPreen, let update = model.preenUpdate, update.app == nil {
            switch update {
            case .here: nil
            case .onMac:
                Text("Yeni sürüm Mac'inizde hazır. Mac'teki Preen'de Cihazlar'dan bu iPhone'u seçip “Güncelle”ye basın. Ayarlarınız yerinde kalır.")
            case .published(let version):
                Text("Preen \(version) çıktı. Önce Mac'teki Preen'i güncelleyin, sonra orada Cihazlar'dan bu iPhone'u seçip “Güncelle”ye basın.")
            }
        } else if app.renewal == .otherAccount {
            if let update = model.sources.updates[app.id] {
                Text("\(update.version.version) sürümü çıktı. Güncellemek için Ayarlar'da imzalandığı Apple ID ile giriş yapın.")
            } else {
                Text("Başka bir Apple ID ile imzalanmış. Yenilemek için Ayarlar'da o hesapla giriş yapın.")
            }
        } else if app.isPreen {
            Text("Süresi dolarsa Preen açılmaz ve yalnızca Mac'ten kurtarılabilir. Bu yüzden hep önce yenilenir.")
        } else if !app.isSignedHere, let update = model.sources.updates[app.id] {
            if app.renewal == .needsCertificate {
                Text("\(update.version.version) sürümü çıktı. Güncellemek için imzalandığı sertifikayı Ayarlar'da yeniden ekleyin.")
            } else {
                Text("\(update.version.version) sürümü çıktı. Mac'ten güncelleyin ya da burada güncellemek için Mac'teki Preen'de bu iPhone'un sayfasından sertifikanızı gönderin.")
            }
        } else {
            switch app.renewal {
            case .here, .otherAccount: nil
            case .needsProfile: Text("Süresini uzatmak için Ayarlar'da bu sertifikaya yeni bir profil ekleyin.")
            case .needsCertificate: Text("İmzalandığı sertifika bu iPhone'dan silinmiş. Yenilemek için Ayarlar'da yeniden ekleyin.")
            case .onMac: Text("Bu uygulama Mac'teki bir sertifikayla imzalanmış. Mac'ten yenileyin.")
            }
        }
    }
}

/// Version, bundle id and what went wrong, for support.
struct AppFacts: View {
    let app: ManagedApp
    var problem: PhoneProblem?

    var body: some View {
        DisclosureGroup("Ayrıntılar") {
            VStack(spacing: 0) {
                if let version = app.version { FactRow(title: "Sürüm", value: version) }
                FactRow(title: "Bundle ID", value: app.record.bundleIdentifier)
                    .textSelection(.enabled)
                if let problem, let details = problem.technicalText {
                    Text(verbatim: details)
                        .font(.footnote.monospaced())
                        .foregroundStyle(Color.muted)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ReportLink(problem: problem).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.subheadline)
        }
        .disclosureGroupStyle(QuietDisclosure())
        .padding(.top, 8)
    }
}

/// Asks before it removes an app with its data.
struct RemoveButton: View {
    let app: ManagedApp
    /// With copies next to it, the user picks which one goes.
    var copies: [ManagedApp] = []
    var isPill = false
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @State private var removing: ManagedApp?

    var body: some View {
        // Preen cannot remove itself.
        if !app.isPreen {
            Group {
                if copies.isEmpty {
                    let button = Button("Kaldır") { removing = app }.accessibilityLabel(Text("\(app.name), kaldır"))
                    if isPill { button.buttonStyle(PillButtonStyle(color: .danger)) } else { button.buttonStyle(TextButtonStyle(color: .danger)) }
                } else {
                    Menu {
                        Section("Hangisi kaldırılsın?") {
                            ForEach([app] + copies) { app in
                                Button(role: .destructive) { removing = app } label: { Text(verbatim: app.name) }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Kaldır")
                            Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).accessibilityHidden(true)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(TextButtonStyle(color: .danger))
                }
            }
            .disabled(model.isBusy)
            .confirmsRemoval(of: $removing, close: close)
        }
    }
}

extension View {
    /// Asks before an app goes with its data.
    func confirmsRemoval(of app: Binding<ManagedApp?>, close: @escaping () -> Void = {}) -> some View {
        modifier(RemovalDialog(app: app, close: close))
    }
}

private struct RemovalDialog: ViewModifier {
    @Binding var app: ManagedApp?
    let close: () -> Void
    @Environment(PhoneModel.self) private var model

    func body(content: Content) -> some View {
        content.alert("\(app?.name ?? "") kaldırılsın mı?",
                      isPresented: Binding(get: { app != nil }, set: { if !$0 { app = nil } }), presenting: app) { app in
            Button("Kaldır", role: .destructive) {
                close()
                Task { await model.uninstall(app.id) }
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Uygulama ve içindeki veriler bu iPhone'dan silinir.")
        }
    }
}
