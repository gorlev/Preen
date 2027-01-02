// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The paired Apple TVs in the settings, each with what this phone installed on
/// it.
struct AppleTVView: View {
    @Environment(PhoneModel.self) private var model
    @State private var problem: PhoneProblem?
    @State private var isAddingCertificate = false
    @State private var removing: PhoneCertificate?
    @State private var forgetting: AppleTV?

    private var list: AppleTVList { model.appleTVs.list }

    var body: some View {
        List {
            Group {
                if let problem {
                    Section { ProblemNote(problem: problem, hides: [.openAppleTVs]).font(.subheadline).foregroundStyle(Color.warn) }
                }
                ForEach(list.tvs) { section($0) }
                if !list.tvs.isEmpty { certificates }
            }
            .listRowBackground(Color.fill)
        }
        .quietGroups()
        .refreshable { problem = await model.refreshAppleTVs() }
        .overlay {
            if list.tvs.isEmpty {
                ContentUnavailableView("Apple TV yok", systemImage: "appletv",
                                       description: Text("Aynı Wi-Fi ağındaki bir Apple TV'yi eşleştirirseniz ona tvOS uygulamaları kurabilirsiniz."))
            }
        }
        .navigationTitle(Text(verbatim: "Apple TV"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("Apple TV Eşleştir") { Task { await model.pairAppleTV() } }
                .buttonStyle(MainButtonStyle(isQuiet: !list.tvs.isEmpty))
                .disabled(model.isBusy)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Color(.systemBackground))
        }
        .confirmsRemoval(of: $removing) { certificate in
            do { try model.appleTVs.removeCertificate(certificate) } catch { problem = .from(error) }
        }
        .confirmationDialog("Bu Apple TV unutulsun mu?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            titleVisibility: .visible, presenting: forgetting) { tv in
            Button("Unut", role: .destructive) { Task { problem = await model.forgetAppleTV(tv.id) } }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Kurulu uygulamalar Apple TV'de kalır. Yeniden kurmak için tekrar eşleştirmeniz gerekir.")
        }
        .sheet(isPresented: $isAddingCertificate) { AddCertificateSheet(isForAppleTV: true) { isAddingCertificate = false } }
    }

    private func section(_ tv: AppleTV) -> some View {
        let apps = list.apps(on: tv.id)
        let renewable = apps.filter { $0.renewal(for: model.account) == .here }
        return Section {
            ForEach(apps) { app in AppleTVAppRow(app: app) { renew(app.id, on: tv) } }
            if renewable.count > 1 {
                Button("Tümünü Yenile") { renew(on: tv) }
                    .frame(minHeight: 28)
                    .disabled(model.isBusy)
            }
            Button("Bu Apple TV'yi Unut", role: .destructive) { forgetting = tv }
                .foregroundStyle(Color.danger)
                .frame(minHeight: 28)
                .disabled(model.isBusy)
        } header: {
            Text(verbatim: tv.name).foregroundStyle(Color.muted)
        } footer: {
            if apps.isEmpty {
                Text("Bir tvOS uygulaması açtığınızda Preen onu buraya kurar.")
            } else if !renewable.isEmpty {
                Text("Yenilerken Apple TV açık ve aynı Wi-Fi ağında olmalı.")
            }
        }
    }

    private func renew(_ app: AppleTVApp.ID? = nil, on tv: AppleTV) {
        problem = nil
        Task { problem = await model.renewOnAppleTV(tv.id, only: app) }
    }

    private var certificates: some View {
        Section {
            ForEach(model.appleTVs.certificates) { certificate in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: certificate.name)
                    CertificateExpiry(certificate: certificate).font(.subheadline)
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .swipeActions(allowsFullSwipe: false) {
                    if !model.isBusy { Button("Sil", systemImage: "trash") { removing = certificate }.tint(.danger) }
                }
            }
            Button("Sertifika Ekle") { isAddingCertificate = true }
                .frame(minHeight: 28)
                .disabled(model.isBusy)
        } header: {
            Text("tvOS Sertifikaları").foregroundStyle(Color.muted)
        } footer: {
            Text("İsteğe bağlı: tvOS profili olan kendi .p12 sertifikanız.")
        }
    }
}

/// An app with how long it opens and how to extend that.
private struct AppleTVAppRow: View {
    let app: AppleTVApp
    let renew: () -> Void
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let renewal = app.renewal(for: model.account)
        let status = model.appleTVs.statuses[app.id]
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: app.name)
                    HStack(spacing: 5) {
                        if status == .renewed {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityLabel(Text("Yenilendi"))
                        }
                        AppleTVExpiry(app: app)
                    }
                    .font(.subheadline)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                switch status {
                case .waiting: Text("Sırada").font(.subheadline).foregroundStyle(Color.muted)
                case .renewing: ProgressView().accessibilityLabel(Text("Yenileniyor"))
                case .renewed, .failed, nil:
                    if renewal == .here {
                        Button("Yenile", action: renew)
                            .buttonStyle(PillButtonStyle(isOnFill: true))
                            .disabled(model.isBusy)
                            .accessibilityLabel(Text("Yenile"))
                            .accessibilityHint(Text(verbatim: app.name))
                    }
                }
            }
            if case .failed(let problem) = status {
                ProblemNote(problem: problem, hides: [.openAppleTVs]).font(.footnote).foregroundStyle(Color.warn)
            } else if let hint = hint(for: renewal) {
                Text(verbatim: hint).font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: 44)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    private func hint(for renewal: AppleTVApp.Renewal) -> String? {
        switch renewal {
        case .here: nil
        case .ownCertificate: String(localized: "Kendi sertifikanızla imzalandı. Süreyi uzatmak için yeni bir tvOS profili ekleyip uygulamayı yeniden kurun.")
        case .otherAccount: PhoneProblem(.appleTV(.otherAccount)).message
        case .needsInstall: PhoneProblem(.appleTV(.needsInstall)).message
        }
    }
}

private struct AppleTVExpiry: View {
    let app: AppleTVApp
    @Environment(PhoneModel.self) private var model

    var body: some View {
        if let date = app.expiresAt {
            if date > model.now() {
                Text("\(DayText.withYear(date)) tarihine kadar").foregroundStyle(Color.muted)
            } else {
                Text("\(DayText.withYear(date)) tarihinde doldu").foregroundStyle(Color.warn)
            }
        } else {
            Text("Tarih yok").foregroundStyle(Color.muted)
        }
    }
}

/// Finds an Apple TV in pairing mode and takes its code. Closes by itself.
struct PairAppleTVSheet: View {
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @State private var code = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        let appleTVs = model.appleTVs
        FittedSheet(alignment: .leading, close: close) {
            switch appleTVs.pairing {
            case .searching: search(appleTVs.candidates)
            case .connecting(let name): progress(name, Text("Bağlanılıyor…"))
            case .awaitingCode(let name): codeStep(name)
            case .checking(let name): progress(name, Text("Eşleştiriliyor…"))
            case .failed(let problem):
                SheetText(title: Text("Eşleştirilemedi")).padding(.trailing, 36)
                ProblemNote(problem: problem).foregroundStyle(Color.warn).padding(.top, 10)
            }
        } actions: {
            switch appleTVs.pairing {
            case .awaitingCode:
                Button("Eşleştir", action: submit).buttonStyle(MainButtonStyle()).disabled(code.count != 6)
            case .failed:
                Button("Yeniden Dene") { Task { await appleTVs.tryAgain() } }.buttonStyle(MainButtonStyle())
            default: EmptyView()
            }
        }
        .task {
            #if DEBUG
            if SampleData.isPlaying { return }
            #endif
            if await appleTVs.pair(isLocalNetworkDenied: model.isLocalNetworkDenied) != nil { model.closeSheet(true) }
        }
        .onChange(of: appleTVs.pairing) { _, step in
            guard case .awaitingCode = step else { return }
            (code, isTyping) = ("", true)
        }
    }

    @ViewBuilder private func search(_ candidates: [AppleTVCandidate]) -> some View {
        SheetText(title: Text("Apple TV eşleştir"),
                  text: Text("Apple TV'de Ayarlar › Kumandalar ve Aygıtlar › Remote Uygulaması ve Aygıtlar ekranını açın ve eşleştirme bitene kadar açık bırakın."))
            .padding(.trailing, 36)
        VStack(spacing: 8) {
            ForEach(candidates) { tv in
                Button { Task { await model.appleTVs.choose(tv) } } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "appletv").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        Text(verbatim: tv.name).font(.body.weight(.medium))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold)).foregroundStyle(Color.muted).accessibilityHidden(true)
                    }
                    .multilineTextAlignment(.leading)
                    .modifier(FieldFrame())
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if candidates.isEmpty { waiting(Text("Apple TV aranıyor…")) }
        }
        .padding(.top, 22)
    }

    @ViewBuilder private func progress(_ name: String, _ text: Text) -> some View {
        SheetText(title: Text(verbatim: name)).padding(.trailing, 36)
        waiting(text).padding(.top, 22)
    }

    private func waiting(_ text: Text) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            text.foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func codeStep(_ name: String) -> some View {
        SheetText(title: Text(verbatim: name), text: Text("Apple TV'de görünen 6 haneli kodu girin.")).padding(.trailing, 36)
        TextField("Eşleştirme kodu", text: $code, prompt: Text("6 haneli kod").foregroundStyle(Color.muted))
            .font(.title2.monospacedDigit())
            .keyboardType(.numberPad)
            .focused($isTyping)
            .onChange(of: code) { _, value in
                code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                if code.count == 6 { submit() }
            }
            .modifier(FieldFrame())
            .padding(.top, 22)
    }

    private func submit() {
        guard code.count == 6 else { return }
        Task { await model.appleTVs.submit(code: code) }
    }
}

/// The install sheet of an app for Apple TV. It stays open while the app is
/// installed: the phone's own list never shows it.
struct AppleTVInstallSheet: View {
    let app: IncomingApp
    let install: () -> Void
    let close: () -> Void
    @Environment(PhoneModel.self) private var model

    private var tvs: [AppleTV] { model.appleTVs.list.tvs }
    private var tv: AppleTV? { model.appleTVs.tv(app.appleTV) }
    private var certificate: PhoneCertificate? { model.certificate(for: app.signer) }
    private var isInstalling: Bool { model.installation?.app.id == app.id }

    var body: some View {
        FittedSheet(icon: AppIcon(incoming: app, model: model, size: 92), close: close) {
            if let installed = app.installedOnAppleTV {
                SheetText(title: Text("Apple TV'ye kuruldu"), text: lifetime(of: installed))
            } else if tvs.isEmpty {
                SheetText(title: Text(verbatim: app.title), text: Text("Bu uygulama Apple TV için. Kurmak için önce Apple TV'nizi eşleştirin."))
            } else {
                SheetText(title: Text(verbatim: app.title))
                facts.padding(.top, 14)
            }
            if !isInstalling, app.installedOnAppleTV == nil, let problem = app.blocker ?? model.installProblem {
                ProblemNote(problem: problem, hides: [.signIn]).font(.subheadline).foregroundStyle(Color.warn).padding(.top, 14)
            } else if app.installedOnAppleTV == nil, model.lacksVPN(app) {
                Text(PhoneProblem(.vpnNeedsPaidAccount).message)
                    .font(.subheadline)
                    .foregroundStyle(Color.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            }
        } actions: {
            actions
        }
    }

    private func lifetime(of installed: AppleTVApp) -> Text {
        guard let date = installed.expiresAt else { return Text(verbatim: app.title) }
        guard installed.mode == .certificate else {
            return Text("\(app.title), \(DayText.full(date)) tarihine kadar açılır. Süreyi Ayarlar › Apple TV ekranında yenileyebilirsiniz.")
        }
        return Text("\(app.title), \(DayText.full(date)) tarihine kadar açılır. Sonra yeniden kurmanız gerekir.")
    }

    private var facts: some View {
        VStack(spacing: 0) {
            target
            Divider()
            FactRow(title: "Sürüm", value: app.version)
            if SignerRow.isShown(for: app, in: model) {
                Divider()
                SignerRow(app: app)
            }
            if let certificate {
                Divider()
                FactRow(title: "Bitiş tarihi", value: DayText.withYear(certificate.expiresAt))
            } else if model.account != nil {
                Divider()
                FactRow(title: "Açık kalacağı süre", value: model.places == nil ? String(localized: "En fazla 1 yıl") : String(localized: "7 gün"))
            }
            if app.refusal == nil {
                Divider()
                OptionsRow(app: app)
            }
        }
    }

    @ViewBuilder private var target: some View {
        if tvs.count == 1 {
            FactRow(title: "Kurulacağı yer", value: tvs[0].name)
        } else {
            let name = tv?.name ?? String(localized: "Seçin")
            Menu {
                Picker("Kurulacağı yer", selection: Binding(get: { app.appleTV }, set: { if let id = $0 { model.choose(appleTV: id) } })) {
                    ForEach(tvs) { Text(verbatim: $0.name).tag(AppleTV.ID?.some($0.id)) }
                }
            } label: {
                HStack(spacing: 6) {
                    FactRow(title: "Kurulacağı yer", value: name)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.medium)).foregroundStyle(Color.muted)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(model.isBusy)
            .accessibilityLabel(Text("Kurulacağı yer"))
            .accessibilityValue(Text(verbatim: name))
        }
    }

    @ViewBuilder private var actions: some View {
        if app.installedOnAppleTV != nil {
            Button("Tamam", action: close).buttonStyle(MainButtonStyle(isQuiet: true))
        } else if isInstalling, let stage = model.installation?.stage {
            HStack(spacing: 12) {
                ProgressView()
                Text(verbatim: stage.text).font(.body.weight(.medium)).monospacedDigit()
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            Button("Durdur") { model.stopInstalling() }
                .buttonStyle(TextButtonStyle())
                .disabled(model.isStopping || stage == .installing)
        } else if tvs.isEmpty {
            Button("Apple TV Eşleştir") { Task { await model.pairAppleTV() } }
                .buttonStyle(MainButtonStyle())
                .disabled(model.isBusy)
        } else if app.blocker == nil {
            Button(action: install) { model.installProblem == nil ? Text("İmzala ve Kur") : Text("Yeniden Dene") }
                .buttonStyle(MainButtonStyle())
                .disabled(model.isBusy || tv == nil)
        }
    }
}
