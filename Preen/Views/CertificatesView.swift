// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension SigningCertificate {
    var statusText: String {
        if isExpired { return String(localized: "Süresi doldu") }
        if isExpiringSoon { return String(localized: "\(daysUntilExpiration) gün kaldı") }
        return String(localized: "Geçerli")
    }

    var statusSymbol: String {
        if isExpired { return "xmark.seal.fill" }
        if isExpiringSoon { return "exclamationmark.triangle.fill" }
        return "checkmark.seal.fill"
    }

    var statusColor: Color {
        if isExpired { return .red }
        if isExpiringSoon { return .orange }
        return .green
    }

    /// "iOS, tvOS" or nil when the profile did not say.
    var platformList: String? {
        platforms.isEmpty ? nil : platforms.joined(separator: ", ")
    }
}

/// The Signing page: the two ways Preen can sign. An Apple ID (free or paid
/// account; Preen gets the certificate and profile itself) and imported
/// certificates (.p12 + profile from a developer account).
struct CertificateList: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.openWindow) private var openWindow
    @State private var pendingRemoval: SigningCertificate?

    var body: some View {
        @Bindable var router = router

        Group {
            if model.certificates.isEmpty && !model.isSignedInWithAppleID {
                SigningEmptyState()
            } else {
                List(selection: $router.signingSelection) {
                    Section("Apple ID") {
                        if let email = model.appleEmail {
                            AppleAccountRow(email: email, team: model.appleTeam)
                                .tag(SigningSelection.appleAccount)
                                .contextMenu {
                                    Button("Çıkış Yap") { model.signOutOfAppleID() }
                                }
                        } else {
                            Button("Apple ID ile Giriş Yap…") { router.present(.appleSignIn) }
                                .buttonStyle(.link)
                                .selectionDisabled()
                        }
                    }
                    Section("Sertifikalar") {
                        if model.certificates.isEmpty {
                            Button("Sertifika İçe Aktar…") { router.present(.importCertificate) }
                                .buttonStyle(.link)
                                .selectionDisabled()
                        }
                        ForEach(model.certificates) { cert in
                            CertificateRow(cert: cert, isDefault: cert.id == model.defaultCertificate?.id)
                                .tag(SigningSelection.certificate(cert.id))
                                .contextMenu {
                                    if cert.id != model.defaultCertificate?.id {
                                        Button("Varsayılan Yap") { model.defaultCertificateID = cert.id }
                                    }
                                    Button("Takım ID'sini Kopyala") { copyToPasteboard(cert.teamIdentifier) }
                                    Divider()
                                    Button("Sertifikayı Kaldır…", role: .destructive) { pendingRemoval = cert }
                                }
                        }
                    }
                }
                .onDeleteCommand {
                    if case .certificate(let id) = router.signingSelection {
                        pendingRemoval = model.certificates.first { $0.id == id }
                    }
                }
            }
        }
        .navigationTitle("İmzalama")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Apple ID ile Giriş Yap…") { router.present(.appleSignIn) }
                        .disabled(model.isSignedInWithAppleID)
                    Button("Sertifika İçe Aktar…") { router.present(.importCertificate) }
                } label: {
                    Label("Ekle", systemImage: "plus")
                }
                .help("Apple ID ile giriş yapın ya da bir sertifika içe aktarın")
            }
        }
        .confirmCertificateRemoval($pendingRemoval)
    }
}

/// Shown before anything is set up: the two ways to sign, one line and one
/// button each.
struct SigningEmptyState: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentUnavailableView {
            Label("İmzalamayı ayarlayın", systemImage: "checkmark.seal")
        } description: {
            VStack(spacing: 10) {
                Text("**Apple ID:** Developer hesabı gerekmez. Ücretsiz hesapla 7 gün geçerli imza alırsınız; Preen bunu otomatik yeniler.")
                Text("**Sertifika:** Apple Developer Program üyesiyseniz kendi .p12 ve .mobileprovision dosyalarınızı kullanın.")
            }
            .frame(maxWidth: 380)
        } actions: {
            Button("Apple ID ile Giriş Yap…") { router.present(.appleSignIn) }
                .buttonStyle(.borderedProminent)
            Button("Sertifika İçe Aktar…") { router.present(.importCertificate) }
            Button("İmzalama Rehberi") { openWindow(id: GuideWindow.id) }
                .buttonStyle(.link)
        }
    }
}

struct AppleAccountRow: View {
    let email: String
    let team: AppleTeam?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(email).lineLimit(1)
                Text(team.map { $0.isFree ? String(localized: "Ücretsiz hesap · \($0.name)") : $0.name }
                     ?? String(localized: "Apple ID"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct CertificateRow: View {
    let cert: SigningCertificate
    let isDefault: Bool

    var body: some View {
        HStack(spacing: 10) {
            // The status is spelled out in the subtitle, so the symbol is not
            // read a second time.
            Image(systemName: cert.statusSymbol)
                .font(.title2)
                .foregroundStyle(cert.statusColor)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(cert.name).lineLimit(1)
                    if isDefault {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Varsayılan sertifika")
                            .accessibilityLabel("Varsayılan")
                    }
                }
                Text(verbatim: "\(cert.platform.label) · \(cert.statusText)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct CertificateDetailContainer: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    var body: some View {
        switch router.signingSelection {
        case .appleAccount where model.isSignedInWithAppleID:
            AppleAccountDetail()
        case .certificate(let id):
            if let cert = model.certificates.first(where: { $0.id == id }) {
                CertificateDetail(cert: cert)
            } else {
                NoSelectionView(title: "Bir sertifika seçin", systemImage: "checkmark.seal")
            }
        default:
            NoSelectionView(title: "Apple ID'yi veya bir sertifikayı seçin", systemImage: "checkmark.seal")
        }
    }
}

struct CertificateDetail: View {
    @Environment(AppModel.self) private var model
    let cert: SigningCertificate
    @State private var pendingRemoval: SigningCertificate?

    private var isDefault: Binding<Bool> {
        Binding(
            get: { model.defaultCertificate?.id == cert.id },
            set: { if $0 { model.defaultCertificateID = cert.id } }
        )
    }

    var body: some View {
        Form {
            Section {
                DetailHeader(title: cert.name, subtitle: cert.teamName) {
                    Image(systemName: cert.statusSymbol)
                        .font(.system(size: 44))
                        .foregroundStyle(cert.statusColor)
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                } actions: {
                    Label(cert.statusText, systemImage: "clock")
                        .foregroundStyle(cert.statusColor)
                }
            }

            Section {
                Toggle("Varsayılan sertifika", isOn: isDefault)
                    .disabled(isDefault.wrappedValue)
            } footer: {
                Text("Kurulum penceresi önce bu sertifikayı seçer; cihazın platformuyla eşleşmiyorsa uygun olan başka bir sertifikayı seçer.")
            }

            Section("Bilgiler") {
                LabeledContent("Tür", value: cert.platform.label)
                LabeledContent("Takım", value: cert.teamName)
                LabeledContent("Takım ID") { CopyableValue(value: cert.teamIdentifier) }
                LabeledContent("Bitiş tarihi") {
                    Text(cert.expirationDate, format: .dateTime.day().month(.wide).year().hour().minute())
                }
                LabeledContent("Provizyon profili") {
                    if cert.hasProvisioningProfile {
                        Label("Var", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label("Eksik", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                if let platforms = cert.platformList {
                    LabeledContent("Profil platformu", value: platforms)
                }
            }

            ExtraProfilesSection(cert: cert)

            Section {
                Button("Sertifikayı Kaldır…", role: .destructive) { pendingRemoval = cert }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(cert.name)
        .confirmCertificateRemoval($pendingRemoval)
    }
}

/// The profiles for extensions. Most people need none, so without one it is a
/// single row.
private struct ExtraProfilesSection: View {
    @Environment(AppModel.self) private var model
    let cert: SigningCertificate
    @State private var isPicking = false
    @State private var isAdding = false
    @State private var problems: [String] = []

    var body: some View {
        Section {
            LabeledContent("Uzantı profilleri") {
                Button("Ekle…") { isPicking = true }
                    .disabled(isAdding || !cert.hasProvisioningProfile)
            }
            .fileImporter(isPresented: $isPicking, allowedContentTypes: [.mobileProvisionType],
                          allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                add(urls)
            }
            ForEach(cert.extraProfiles ?? []) { profile in
                LabeledContent {
                    HStack {
                        expiry(of: profile)
                        Button("Kaldır", systemImage: "minus.circle") {
                            problems = []
                            model.removeExtraProfile(profile, from: cert.id)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Bu profili kaldır")
                        .accessibilityLabel("\(profile.appID) profilini kaldır")
                    }
                } label: {
                    Text(verbatim: profile.appID).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: profile.name).lineLimit(1)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                Text("Yalnızca widget veya klavye gibi uzantıları ayrı bir App ID isteyen uygulamalar için gerekir. Preen her uzantıya uygun profili kendisi seçer.")
            }
        }
        .onChange(of: cert.id) { problems = [] }
    }

    @ViewBuilder private func expiry(of profile: ExtraProfile) -> some View {
        let date = profile.expiresAt.formatted(date: .abbreviated, time: .omitted)
        if profile.isExpired() {
            Text("Süresi doldu").foregroundStyle(.red)
        } else {
            Text(verbatim: date)
        }
    }

    private func add(_ urls: [URL]) {
        problems = []
        isAdding = true
        Task {
            let found = await model.addExtraProfiles(from: urls, to: cert.id)
            isAdding = false
            problems = found
        }
    }
}

private extension View {
    /// Removing a certificate deletes its stored .p12, profile and password,
    /// which cannot be undone, so it asks first.
    func confirmCertificateRemoval(_ pending: Binding<SigningCertificate?>) -> some View {
        modifier(CertificateRemovalConfirmation(pending: pending))
    }
}

private struct CertificateRemovalConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Binding var pending: SigningCertificate?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            String(localized: "“\(pending?.name ?? "")” kaldırılsın mı?"),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { cert in
            Button("Kaldır", role: .destructive) {
                if router.signingSelection == .certificate(cert.id) { router.signingSelection = nil }
                model.removeCertificate(cert)
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Preen'in sakladığı .p12, profil ve parola silinir. Bu sertifikayı yeniden kullanmak için dosyaları tekrar içe aktarmanız gerekir.")
        }
    }
}
