// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// The main screen: a headline, the apps and one button.
struct HomeView: View {
    @Binding var local: LocalSheet?
    let browse: () -> Void
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @State private var picksFile = false
    @State private var asksLink = false
    @State private var link = ""

    private var plan: HomePlan {
        HomePlan(apps: model.apps, installing: model.installation?.app, now: model.now())
    }

    var body: some View {
        let plan = plan
        Group {
            if height == .compact, !typeSize.isAccessibilitySize {
                landscape(plan)
            } else {
                portrait(plan)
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
    }

    private func portrait(_ plan: HomePlan) -> some View {
        // A headline in very large text would leave no room for the apps.
        let scrollsHeader = typeSize.isAccessibilitySize
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if scrollsHeader { header(plan) }
                list(plan).padding(.top, 24)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .refreshable { await model.refresh() }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !scrollsHeader {
                header(plan)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 4)
                    .background(Color(.systemBackground))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MainAction(plan: plan, browse: browse)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Color(.systemBackground))
        }
    }

    /// The headline and the button beside the apps.
    private func landscape(_ plan: HomePlan) -> some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Headline(plan: plan)
                        HomeNotes()
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                MainAction(plan: plan, browse: browse)
            }
            .frame(maxWidth: 300)
            ScrollView { list(plan).padding(.bottom, 16) }
                .refreshable { await model.refresh() }
            addButton
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    private var addButton: some View {
        AddButton(pickFile: { picksFile = true }, askLink: {
            link = ""
            asksLink = true
        })
    }

    @ViewBuilder private func header(_ plan: HomePlan) -> some View {
        let isLarge = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 0) {
            if isLarge {
                HStack(spacing: 10) {
                    Spacer()
                    addButton
                }
                .padding(.bottom, 8)
                Headline(plan: plan)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Headline(plan: plan)
                        .padding(.top, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    addButton
                }
                .padding(.trailing, -4)
            }
            HomeNotes()
        }
        .padding(.top, 6)
    }

    @ViewBuilder private func list(_ plan: HomePlan) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            if plan.entries.isEmpty {
                Text("Dosyalar'dan, bir bağlantıdan ya da kaynaklardan uygulama kurabilirsiniz.")
                    .foregroundStyle(Color.muted)
            } else {
                UpdateRow()
                AppListView(plan: plan) { app in show(app) }
            }
            ReminderOffer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// An app with a new version opens on it; everything else is there too.
    private func show(_ app: ManagedApp) {
        if !model.isBusy {
            model.offerUpdate(for: app.id)
            if model.incoming != nil { return }
        }
        local = .app(app.id)
    }
}

private struct Headline: View {
    let plan: HomePlan
    @Environment(PhoneModel.self) private var model
    @ScaledMetric(relativeTo: .title) private var size = 30

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: min(size, 52), weight: .bold))
            .tracking(-0.5)
            .lineLimit(4)
            .minimumScaleFactor(0.7)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
            .animation(.default, value: text)
            .accessibilityAddTraits(.isHeader)
    }

    private var text: String {
        if let app = model.installation?.app {
            return app.replaces == nil ? String(localized: "\(app.name) kuruluyor")
                : String(localized: "\(app.name) güncelleniyor")
        }
        if model.activity == .renewing { return String(localized: "Yenileniyor") }
        return plan.headline.text
    }
}

private struct AddButton: View {
    @Environment(PhoneModel.self) private var model
    let pickFile: () -> Void
    let askLink: () -> Void

    var body: some View {
        Menu {
            Button("Dosyalar'dan Seç", systemImage: "doc", action: pickFile)
            Button("Bağlantıdan İndir", systemImage: "link", action: askLink)
        } label: {
            RoundSymbol(name: "plus")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Uygulama Ekle"))
        .disabled(model.isBusy && model.activity != .reading)
    }
}

/// "Tümünü Yenile", or "Durdur" while something runs.
/// Above the apps while some have new versions to install here.
private struct UpdateRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let apps = model.updatableApps
        if let first = apps.first, model.installation == nil {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Text("\(apps.count) uygulama için güncelleme var")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if apps.count == 1 {
                        Button("Güncelle") { model.offerUpdate(for: first.id) }
                    } else {
                        Button("Tümünü Güncelle") { Task { await model.updateAll() } }
                    }
                }
                .buttonStyle(PillButtonStyle())
                .disabled(model.isBusy)
            }
        }
    }
}

private struct MainAction: View {
    let plan: HomePlan
    let browse: () -> Void
    @Environment(PhoneModel.self) private var model

    var body: some View {
        if model.activity == .renewing {
            Button("Durdur") { model.stopRenewing() }
                .buttonStyle(MainButtonStyle(isQuiet: true))
                .disabled(model.isStopping)
        } else if model.installation != nil {
            Button("Durdur") { model.stopInstalling() }
                .buttonStyle(MainButtonStyle(isQuiet: true))
                .disabled(model.isStopping)
        } else if !model.renewableApps.isEmpty {
            Button("Tümünü Yenile") { Task { await model.renew() } }
                .buttonStyle(MainButtonStyle(isQuiet: !plan.isUrgent))
                .disabled(model.isBusy)
        } else if model.apps.isEmpty {
            Button("Kaynaklara Göz At", action: browse)
                .buttonStyle(MainButtonStyle())
        }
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
