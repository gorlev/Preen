// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// The main screen: how things stand, new versions and the installed apps.
struct HomeView: View {
    @Binding var local: LocalSheet?
    let browse: () -> Void
    @Environment(PhoneModel.self) private var model
    @Environment(\.verticalSizeClass) private var height
    /// Room for two columns, as on an iPad on its side.
    @State private var isWide = false
    @State private var picksFile = false
    @State private var asksLink = false
    @State private var link = ""
    @State private var removing: ManagedApp?
    @State private var search = ""
    @AppStorage("appSort") private var sort = AppSort.timeLeft

    private var plan: HomePlan {
        HomePlan(apps: model.apps, installing: model.installation?.app, sort: sort, now: model.now())
    }

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let plan = plan
        let offersFinding = plan.entries.count >= AppSearch.minimumCount
        return NavigationStack {
            content(plan)
                .findsApps(isOn: offersFinding || isSearching, inToolbar: isWide, search: $search)
                .navigationTitle("Uygulamalarım")
                .toolbarTitleDisplayMode(.inlineLarge)
                .toolbar {
                    if offersFinding { ToolbarItem(placement: .topBarTrailing) { sortMenu } }
                    if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
                    ToolbarItem(placement: .topBarTrailing) { addMenu }
                }
        }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.ipa]) { result in
            guard case .success(let file) = result else { return }
            Task { await model.open(file: file) }
        }
        .alert("Bağlantıdan İndir", isPresented: $asksLink) {
            TextField("https://…", text: $link)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Vazgeç", role: .cancel) {}
            Button("İndir") {
                guard let url = WebAddress.url(link) else { return }
                Task { await model.open(link: url) }
            }
            .disabled(WebAddress.url(link) == nil)
        } message: {
            Text(".ipa dosyasının bağlantısını yapıştırın.")
        }
        .confirmsRemoval(of: $removing)
    }

    private var sortMenu: some View {
        Menu("Sırala", systemImage: "arrow.up.arrow.down") {
            Picker("Sırala", selection: $sort) {
                Text("Kalan Süre").tag(AppSort.timeLeft)
                Text("Ad").tag(AppSort.name)
            }
        }
    }

    private var addMenu: some View {
        Menu("Uygulama Ekle", systemImage: "plus") {
            Button("Dosyalar'dan Seç", systemImage: "doc") { picksFile = true }
            Button("Bağlantıdan İndir", systemImage: "link") {
                link = ""
                asksLink = true
            }
        }
        .disabled(model.isBusy && model.activity != .reading)
    }

    private func content(_ plan: HomePlan) -> some View {
        let updatable = model.updatableApps.map(\.id)
        let found = plan.entries.filter { AppSearch.matches($0.name, search) }
        let updates = found.filter { updatable.contains($0.id) }
        let others = found.filter { !updatable.contains($0.id) }
        let isSplit = isWide && height == .regular && !plan.entries.isEmpty
        return HStack(spacing: 0) {
            if isSplit {
                // What matters most stays in view next to the apps.
                list(plan) {
                    Section { StatusCard(plan: plan) }
                    if ReminderOffer.isShown(in: model) { Section { ReminderOffer() } }
                }
                .frame(width: 400)
                .scrollBounceBehavior(.basedOnSize)
            }
            list(plan) {
                if !isSplit, !isSearching { Section { StatusCard(plan: plan) } }
                if !updates.isEmpty {
                    // The button updates every app, not only those found.
                    Section { rows(updates) } header: { UpdatesHeader(count: isSearching ? 0 : updates.count) }
                }
                if !others.isEmpty {
                    Section { rows(others) } header: {
                        if !updates.isEmpty { Text("Diğerleri").foregroundStyle(Color.muted) }
                    }
                }
                if !isSplit, !isSearching, ReminderOffer.isShown(in: model) { Section { ReminderOffer() } }
            }
            .overlay { if isSearching, found.isEmpty { ContentUnavailableView.search(text: search) } }
        }
        .frame(maxWidth: isSplit ? 1_120 : nil)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 900 } action: { isWide = $0 }
        .overlay {
            if plan.entries.isEmpty {
                VStack(spacing: 24) {
                    SheetText(title: Text("Henüz uygulama yok"),
                              text: Text("Dosyalar'dan, bir bağlantıdan ya da kaynaklardan uygulama kurabilirsiniz."))
                    Button("Kaynaklara Göz At", action: browse).buttonStyle(MainButtonStyle()).frame(maxWidth: 260)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            }
        }
    }

    private func list(_ plan: HomePlan, @ViewBuilder content: () -> some View) -> some View {
        List { Group(content: content).listRowBackground(Color.fill) }
            .quietGroups()
            .animation(.default, value: plan)
            .refreshable {
                await model.refresh()
                await model.checkForUpdates()
            }
    }

    private func rows(_ entries: [HomePlan.Entry]) -> some View {
        ForEach(entries) { entry in
            AppRow(entry: entry) { local = .app($0.id) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if case .app(let app) = entry, !app.isPreen, !model.isBusy {
                        Button("Kaldır", systemImage: "trash") { removing = app }.tint(.danger)
                    }
                }
                .swipeActions(edge: .leading) {
                    if case .app(let app) = entry, app.isRenewable, !model.isBusy {
                        Button("Yenile", systemImage: "arrow.clockwise") { Task { await model.renew(only: app.id) } }
                            .tint(.accentColor)
                    }
                }
        }
    }
}

private extension View {
    /// A search field that scrolls away with the list, or in the toolbar where
    /// there is room.
    @ViewBuilder func findsApps(isOn: Bool, inToolbar: Bool, search: Binding<String>) -> some View {
        if isOn {
            searchable(text: search, placement: inToolbar ? .toolbar : .navigationBarDrawer(displayMode: .automatic),
                       prompt: Text("Uygulama ara"))
                .autocorrectionDisabled()
        } else {
            self
        }
    }
}

/// What matters most now, how a run is going, and the one button for it.
private struct StatusCard: View {
    let plan: HomePlan
    @Environment(PhoneModel.self) private var model

    var body: some View {
        if !plan.entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: text)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)
                HomeNotes()
                if model.activity == .renewing, let progress = model.progress, progress.total > 1 {
                    ProgressView(value: Double(progress.done), total: Double(progress.total)).padding(.top, 14)
                }
                action.padding(.top, 16)
            }
            .padding(.vertical, 8)
            .animation(.default, value: text)
        }
    }

    private var text: String {
        if let app = model.installation?.app {
            return app.replaces == nil ? String(localized: "\(app.title) kuruluyor")
                : String(localized: "\(app.title) güncelleniyor")
        }
        if model.activity == .renewing { return String(localized: "Yenileniyor") }
        return plan.headline.text
    }

    /// "Tümünü Yenile", or "Durdur" while something runs.
    @ViewBuilder private var action: some View {
        if model.activity == .renewing {
            Button("Durdur") { model.stopRenewing() }
                .buttonStyle(CardButtonStyle(isQuiet: true))
                .disabled(model.isStopping)
        } else if model.installation != nil {
            Button("Durdur") { model.stopInstalling() }
                .buttonStyle(CardButtonStyle(isQuiet: true))
                .disabled(model.isStopping)
        } else if !model.renewableApps.isEmpty {
            Button("Tümünü Yenile") { Task { await model.renew() } }
                .buttonStyle(CardButtonStyle(isQuiet: !plan.isUrgent))
                .disabled(model.isBusy)
        }
    }
}

/// `MainButtonStyle` on a filled group.
private struct CardButtonStyle: ButtonStyle {
    let isQuiet: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isQuiet ? Color.accentColor : .onAccent)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(isQuiet ? Color.accentColor.opacity(0.12) : .accentColor, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

private struct UpdatesHeader: View {
    let count: Int
    @Environment(PhoneModel.self) private var model

    var body: some View {
        HStack {
            Text("Güncellemeler").foregroundStyle(Color.muted)
            Spacer()
            if count > 1 {
                Button("Tümünü Güncelle") { Task { await model.updateAll() } }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .disabled(model.isBusy)
            }
        }
        .textCase(nil)
    }
}

extension UTType {
    static let ipa = UTType(importedAs: "com.apple.itunes.ipa")
}

enum WebAddress {
    /// What the user typed or pasted, with "https://" when it is missing.
    static func url(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "https://\(text)"),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.contains(".") == true else { return nil }
        return url
    }
}

/// Shown until the Mac has handed over its information, or the user chose a
/// pairing file.
struct SetupView: View {
    @Binding var local: LocalSheet?
    @Environment(PhoneModel.self) private var model
    @State private var picksFile = false

    var body: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: 0) {
                    Image("PreenIcon")
                        .resizable()
                        .frame(width: 104, height: 104)
                        .padding(.bottom, 28)
                        .accessibilityHidden(true)
                    SheetText(title: Text("Mac'inizle başlayın"),
                              text: Text("iPhone'u Mac'inize bağlayın ve Preen'de “Preen'i iPhone'a Kur”u seçin. Sonrasında Mac gerekmez."))
                    if let problem = model.problem { ProblemNote(problem: problem).padding(.top, 24) }
                    withoutMac.padding(.top, 28)
                    Button("Hakkında") { local = .about }
                        .buttonStyle(TextButtonStyle(color: .muted))
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
                .padding(.vertical, 24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .task { await model.waitForTransfer() }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.data]) { result in
            guard case .success(let file) = result else { return }
            Task { await model.setUp(withPairingFile: file) }
        }
    }

    /// The quiet second way.
    @ViewBuilder private var withoutMac: some View {
        if model.activity == .checking {
            ProgressView().frame(minHeight: 44).accessibilityLabel(Text("Eşleştirme dosyası denetleniyor"))
        } else {
            Button("Eşleştirme dosyası seç") { picksFile = true }
                .buttonStyle(TextButtonStyle())
                .disabled(model.isBusy)
        }
        Text("Preen'in kurulu olduğu bir Mac yoksa bu dosyayı bir kez herhangi bir bilgisayarda oluşturmanız gerekir.")
            .font(.footnote)
            .foregroundStyle(Color.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 12)
    }
}
