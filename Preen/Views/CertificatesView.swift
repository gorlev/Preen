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

struct CertificateList: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.openWindow) private var openWindow
    @State private var pendingRemoval: SigningCertificate?

    var body: some View {
        @Bindable var router = router

        Group {
            if model.certificates.isEmpty {
                ContentUnavailableView {
                    Label("Sertifika yok", systemImage: "checkmark.seal")
                } description: {
                    Text("İmzalamak için bir .p12 sertifikası ve onunla eşleşen .mobileprovision profili gerekir.")
                } actions: {
                    Button("Sertifika İçe Aktar…") { router.present(.importCertificate) }
                    Button("İmzalama Rehberi") { openWindow(id: GuideWindow.id) }
                }
            } else {
                List(model.certificates, selection: $router.certificateSelection) { cert in
                    CertificateRow(cert: cert, isDefault: cert.id == model.defaultCertificate?.id)
                        .tag(cert.id)
                        .contextMenu {
                            if cert.id != model.defaultCertificate?.id {
                                Button("Varsayılan Yap") { model.defaultCertificateID = cert.id }
                            }
                            Button("Takım ID'sini Kopyala") { copyToPasteboard(cert.teamIdentifier) }
                            Divider()
                            Button("Sertifikayı Kaldır…", role: .destructive) { pendingRemoval = cert }
                        }
                }
                .onDeleteCommand {
                    pendingRemoval = model.certificates.first { $0.id == router.certificateSelection }
                }
            }
        }
        .navigationTitle("Sertifikalar")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Sertifika İçe Aktar…", systemImage: "plus") { router.present(.importCertificate) }
                    .help(".p12 ve .mobileprovision içe aktar (⇧⌘O)")
            }
        }
        .confirmCertificateRemoval($pendingRemoval)
    }
}

struct CertificateRow: View {
    let cert: SigningCertificate
    let isDefault: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: cert.statusSymbol)
                .font(.title2)
                .foregroundStyle(cert.statusColor)
                .frame(width: 32)
                .accessibilityLabel(cert.statusText)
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
    }
}

struct CertificateDetailContainer: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    var body: some View {
        if let cert = model.certificates.first(where: { $0.id == router.certificateSelection }) {
            CertificateDetail(cert: cert)
        } else {
            NoSelectionView(title: "Bir sertifika seçin", systemImage: "checkmark.seal")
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

            Section {
                Button("Sertifikayı Kaldır…", role: .destructive) { pendingRemoval = cert }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(cert.name)
        .confirmCertificateRemoval($pendingRemoval)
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
                if router.certificateSelection == cert.id { router.certificateSelection = nil }
                model.removeCertificate(cert)
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Preen'in sakladığı .p12, profil ve parola silinir. Bu sertifikayı yeniden kullanmak için dosyaları tekrar içe aktarmanız gerekir.")
        }
    }
}
