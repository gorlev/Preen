// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SettingsView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var confirmsRemoval = false
    #if DEBUG
    @State private var opensAppleTV = [.appletv, .appletvs, .tvrenewal].contains(SampleScreen.requested)
    @State private var opensCertificates = SampleScreen.requested == .certificates || SampleScreen.requested == .addcertificate
    #endif

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        NavigationLink { AccountView() } label: { AccountCard() }
                    }
                    Section {
                        NavigationLink { CertificateListView() } label: {
                            SettingRow(symbol: "signature", title: "Sertifikalar",
                                       value: model.certificates.isEmpty ? "" : "\(model.certificates.count)")
                        }
                        NavigationLink { AppleTVView() } label: {
                            SettingRow(symbol: "appletv", title: "Apple TV",
                                       value: model.appleTVs.list.tvs.isEmpty ? "" : "\(model.appleTVs.list.tvs.count)")
                        }
                        NavigationLink { AutomaticRenewalView() } label: {
                            SettingRow(symbol: "clock.arrow.2.circlepath", title: "Otomatik Yenileme", value: "")
                        }
                        ConnectionRow()
                    }
                    Section { notifications } header: {
                        Text("Bildirimler").foregroundStyle(Color.muted)
                    }
                    Section {
                        NavigationLink { AboutView() } label: {
                            SettingRow(symbol: "info.circle", title: "Hakkında", value: AboutView.version)
                        }
                    }
                    Section { removal }
                }
                .listRowBackground(Color.fill)
            }
            .quietGroups()
            .navigationTitle("Ayarlar")
            .toolbarTitleDisplayMode(.inlineLarge)
            #if DEBUG
            .navigationDestination(isPresented: $opensCertificates) { CertificateListView() }
            .navigationDestination(isPresented: $opensAppleTV) { AppleTVView() }
            #endif
        }
    }

    // MARK: Notifications

    @ViewBuilder private var notifications: some View {
        Toggle("Uygulama kapanmadan önce", isOn: Binding(
            get: { model.state?.remindersEnabled == true && model.remindersAllowed },
            set: { isOn in Task { await model.setReminders(isOn) } }))
            .tint(.accentColor)
            .frame(minHeight: 28)
        Toggle("Güncelleme çıkınca", isOn: Binding(
            get: { model.updateNotificationsEnabled },
            set: { isOn in Task { await model.setUpdateNotifications(isOn) } }))
            .tint(.accentColor)
            .frame(minHeight: 28)
        if model.updateNotificationsEnabled, model.sources.isBackgroundRefreshOff {
            Text("Arka Planda Uygulama Yenileme kapalı. Güncellemelere yalnızca Preen açıkken bakılır.")
                .font(.footnote)
                .foregroundStyle(Color.muted)
        }
        if !model.remindersAllowed, model.state?.remindersEnabled == true || model.state?.updateNotificationsEnabled == true {
            Button("Ayarlar'da İzin Ver") {
                openURL(URL(string: UIApplication.openNotificationSettingsURLString)!)
            }
            .frame(minHeight: 28)
        }
    }

    private var removal: some View {
        Button("Bu iPhone'daki Verileri Sil", role: .destructive) { confirmsRemoval = true }
            .foregroundStyle(Color.danger)
            .frame(minHeight: 28)
            .disabled(model.isBusy)
            .confirmationDialog("Preen'in verileri silinsin mi?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Verileri Sil", role: .destructive) { Task { await model.removeData() } }
                Button("Vazgeç", role: .cancel) {}
            } message: {
                Text("Apple oturumu, sertifikalar, eşleştirme bilgisi ve uygulama listesi silinir. Kurulu uygulamalarınız kalır. Yeniden yenilemek için bir bilgisayara bağlanmanız gerekir.")
            }
    }
}

/// A title with its value at the end, or below it when there is no room. The
/// list adds the rest of the height.
struct ValueRow: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(title)
                Spacer(minLength: 0)
                Text(verbatim: value).foregroundStyle(Color.muted)
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(verbatim: value).foregroundStyle(Color.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }
}

/// A `ValueRow` behind a symbol.
private struct SettingRow: View {
    static let textInset: CGFloat = 40
    let symbol: String
    let title: LocalizedStringKey
    let value: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            // Very large text needs the whole width.
            if !typeSize.isAccessibilitySize {
                Image(systemName: symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: Self.textInset - 12, alignment: .center)
                    .padding(.trailing, 12)
                    .accessibilityHidden(true)
            }
            ValueRow(title: title, value: value)
        }
    }
}

/// Who signs, and how many of the places of a free account are taken.
private struct AccountCard: View {
    @Environment(PhoneModel.self) private var model
    @ScaledMetric(relativeTo: .title3) private var size = 52

    var body: some View {
        let account = model.account
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.accentColor)
                if let letter = account?.email.first {
                    Text(verbatim: String(letter).localizedUppercase).font(.title3.weight(.semibold))
                } else {
                    Image(systemName: "person.fill").font(.title3)
                }
            }
            .foregroundStyle(Color.onAccent)
            .frame(width: min(size, 76), height: min(size, 76))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let account {
                    Text(verbatim: account.email).font(.headline).lineLimit(1).truncationMode(.middle)
                    if let places = model.places {
                        Text("Ücretsiz hesap").font(.subheadline).foregroundStyle(Color.muted)
                        dots(places).padding(.top, 4)
                    } else if let team = account.teams.first(where: { $0.id == account.teamID }) {
                        Text(verbatim: team.name).font(.subheadline).foregroundStyle(Color.muted).lineLimit(1)
                    }
                } else {
                    Text("Apple ID ile giriş").font(.headline)
                    Text("Uygulamaları kendi hesabınızla imzalayın.").font(.subheadline).foregroundStyle(Color.muted)
                }
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func dots(_ places: AppPlaces) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<places.limit, id: \.self) { index in
                Capsule()
                    .fill(index < places.used ? Color.accentColor : Color.muted.opacity(0.25))
                    .frame(width: 26, height: 5)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Dolu uygulama yeri"))
        .accessibilityValue(Text(verbatim: "\(places.used)/\(places.limit)"))
    }
}

/// Tries the connection to this phone's own services.
private struct ConnectionRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { Task { await model.checkConnection() } } label: {
                HStack(spacing: 12) {
                    SettingRow(symbol: "wifi", title: "Bağlantıyı Denetle", value: result)
                    if model.activity == .checking { ProgressView() }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(model.isBusy)
            .padding(.vertical, -8)
            Group {
                if model.activity == .checking {
                    Text("Denetleme birkaç dakika sürebilir.")
                } else {
                    switch model.check {
                    case .success(let check) where check.works: TechnicalDetails(text: check.report)
                    case .success(let check): ProblemNote(problem: PhoneProblem(.device, details: check.report))
                    case .failure(let problem): ProblemNote(problem: problem)
                    case nil: EmptyView()
                    }
                    if let date = model.state?.checkedAt {
                        Text("Süreler en son \(DayText.full(date)) tarihinde okundu.")
                    }
                }
            }
            .font(.footnote)
            .foregroundStyle(Color.muted)
            .padding(.leading, typeSize.isAccessibilitySize ? 0 : SettingRow.textInset)
        }
    }

    private var result: String {
        guard model.activity != .checking else { return "" }
        return switch model.check {
        case .success(let check) where check.works: String(localized: "Çalışıyor")
        case nil: model.isOnWiFi == false ? String(localized: "Wi-Fi yok") : ""
        default: String(localized: "Çalışmıyor")
        }
    }
}

private struct AccountView: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        List {
            Section {
                if let account = model.account {
                    ValueRow(title: "Apple ID", value: account.email)
                    if account.teams.count > 1 {
                        Picker("Takım", selection: Binding(get: { account.teamID }, set: { model.use(team: $0) })) {
                            ForEach(account.teams) { Text(verbatim: name(of: $0)).tag($0.id) }
                        }
                        .tint(.muted)
                        .disabled(model.isBusy)
                    } else if let team = account.teams.first(where: { $0.id == account.teamID }) {
                        ValueRow(title: "Takım", value: name(of: team))
                    }
                    if let places = model.places {
                        ValueRow(title: "Dolu uygulama yeri", value: "\(places.used)/\(places.limit)")
                    }
                }
                Button(model.account == nil ? "Giriş Yap" : "Yeniden Giriş Yap") { Task { await model.openSignIn() } }
                    .frame(minHeight: 28)
                    .disabled(model.isBusy)
            }
            .listRowBackground(Color.fill)
        }
        .quietGroups()
        .navigationTitle("Apple ID")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func name(of team: AppleTeam) -> String {
        team.isFree ? String(localized: "Ücretsiz hesap") : team.name
    }
}

struct AboutView: View {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    @State private var showsWelcome = false

    var body: some View {
        List {
            Section {
                ValueRow(title: "Sürüm", value: "\(Self.version) (\(PhoneAppRelease.running.build))")
                ValueRow(title: "Lisans", value: "GPL-3.0")
                Link("Kaynak Kodu", destination: URL(string: "https://github.com/gorlev/Preen")!)
                    .frame(minHeight: 28)
                NavigationLink("Üçüncü Taraf Lisansları") { LicensesView() }
                    .frame(minHeight: 28)
            }
            .listRowBackground(Color.fill)
            Section { Button("Tanıtımı Göster") { showsWelcome = true }.frame(minHeight: 28) }
                .listRowBackground(Color.fill)
        }
        .quietGroups()
        .navigationTitle("Hakkında")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showsWelcome) { WelcomeView(isReplay: true) { showsWelcome = false } }
    }
}
