// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Signing in with an Apple ID: credentials, then the two-factor code, then
/// done. Opens by itself when a background refresh needs a code.
struct AppleSignInSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    private var state: AppleIDLoginState { model.appleLoginState }

    private var isWorking: Bool {
        if case .loggingIn = state { return true }
        return false
    }

    private var needsCode: Bool {
        if case .needsCode = state { return true }
        return false
    }

    private var canSignIn: Bool {
        email.contains("@") && !password.isEmpty && !isWorking
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if needsCode { codeSection } else { credentialsSection }
            }
            .formStyle(.grouped)
            .fitsContent()

            HStack {
                if isWorking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Apple'a bağlanılıyor…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                Button("Vazgeç") {
                    if isWorking || needsCode { model.cancelAppleLogin() }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if needsCode {
                    Button("Doğrula") { model.submitAppleCode(code) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(code.count != 6)
                } else {
                    Button("Giriş Yap") { model.signInWithAppleID(email: email, password: password) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSignIn)
                }
            }
            .padding(20)
        }
        .frame(width: 480)
        .noInitialFocus()
        .onAppear { if email.isEmpty { email = model.appleEmail ?? "" } }
        .onChange(of: state) { _, new in
            switch new {
            case .loggedIn:
                password = ""
                dismiss()
            case .needsCode:
                codeFocused = true
            default:
                break
            }
        }
    }

    // MARK: Steps

    private var credentialsSection: some View {
        Section {
            TextField("Apple ID", text: $email, prompt: Text(verbatim: "ad@ornek.com"))
                .textContentType(.username)
                .disabled(isWorking)
            SecureField("Parola", text: $password)
                .textContentType(.password)
                .disabled(isWorking)
                .onSubmit { if canSignIn { model.signInWithAppleID(email: email, password: password) } }
        } header: {
            Text("Apple ID ile Giriş Yap")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if case .failed(let error) = state {
                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Developer hesabı gerekmez. Parolanız yalnızca Apple'a gönderilir ve uygulamaları her hafta otomatik yenileyebilmek için bu Mac'in Keychain'inde saklanır.")
                Text("Giriş için bir anisette sunucusundan cihaz doğrulama verisi alınır. Bu sunucu IP adresinizi görür; Apple ID'nizi, parolanızı ve kodlarınızı görmez.")
            }
        }
    }

    @ViewBuilder private var codeSection: some View {
        Section {
            TextField("Doğrulama kodu", text: $code, prompt: Text(verbatim: "000000"))
                .font(.title3.monospacedDigit())
                .focused($codeFocused)
                .onChange(of: code) { _, value in
                    code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    if code.count == 6 { model.submitAppleCode(code) }
                }
            if case .needsCode(let numbers, _) = state, !numbers.isEmpty {
                LabeledContent("Kod gelmedi mi?") {
                    Menu("SMS ile Gönder") {
                        ForEach(numbers) { number in
                            Button(number.number) { model.requestAppleSMS(numberID: number.id) }
                        }
                    }
                    .fixedSize()
                }
            }
        } header: {
            Text("İki Adımlı Doğrulama")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if case .needsCode(_, let lastError) = state, let lastError {
                    Label(lastError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                Text("Apple aygıtlarınızda görünen 6 haneli kodu girin.")
            }
        }
    }
}

/// The signed-in Apple account: team, free-account usage, Apple-side
/// certificates (revocable), and signing out.
struct AppleAccountDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @State private var pendingRevoke: AppleCertificateInfo?
    @State private var revokeError: String?

    var body: some View {
        Form {
            Section {
                DetailHeader(title: model.appleEmail ?? "", subtitle: subtitle) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.secondary)
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                } actions: {
                    Button("Çıkış Yap") { model.signOutOfAppleID() }
                }
            }

            if model.appleTeams.count > 1 {
                Section {
                    Picker("Takım", selection: Binding(
                        get: { model.appleTeam?.id },
                        set: { model.appleTeamID = $0; model.refreshAppleUsage() })) {
                        ForEach(model.appleTeams) { team in
                            Text(team.name).tag(Optional(team.id))
                        }
                    }
                }
            }

            statusSection

            Section {
                if let usage = model.appleUsage {
                    if let available = usage.appIDsAvailable {
                        LabeledContent("Kalan App ID", value: "\(available)")
                    }
                    LabeledContent("Kayıtlı cihaz", value: "\(usage.devices)")
                } else {
                    LabeledContent("Kullanım") {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(Text("Yükleniyor…"))
                    }
                }
            } header: {
                Text("Kullanım")
            } footer: {
                if model.appleTeam?.isFree ?? true {
                    Text("Ücretsiz hesapta imzalar 7 gün geçerlidir ve Preen bunları otomatik yeniler. Her cihazda aynı anda en fazla 3 uygulama çalışabilir ve 7 günde en fazla 10 yeni App ID oluşturulabilir.")
                }
            }

            if let certificates = model.appleUsage?.certificates, !certificates.isEmpty {
                Section {
                    ForEach(certificates) { certificate in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(certificate.machineName ?? certificate.name)
                                if let expires = certificate.expires {
                                    Text("Bitiş: \(expires.formatted(date: .abbreviated, time: .omitted))")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("İptal Et…", role: .destructive) { pendingRevoke = certificate }
                        }
                    }
                } header: {
                    Text("Apple'daki Sertifikalar")
                } footer: {
                    if let revokeError {
                        Label(revokeError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    } else {
                        Text("Sertifika sınırına ulaşırsanız birini iptal edin. İptal edilen sertifikayla imzalanmış uygulamalar açılmaz; Preen ile yeniden kurmanız gerekir.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(model.appleEmail ?? "Apple ID")
        .onAppear { model.refreshAppleUsage() }
        .confirmationDialog(
            String(localized: "Bu sertifika iptal edilsin mi?"),
            isPresented: Binding(get: { pendingRevoke != nil }, set: { if !$0 { pendingRevoke = nil } }),
            presenting: pendingRevoke
        ) { certificate in
            Button("İptal Et", role: .destructive) {
                Task {
                    do { try await model.revokeAppleCertificate(certificate); revokeError = nil }
                    catch { revokeError = describe(error) }
                }
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Bu sertifikayla imzalanmış uygulamalar tüm cihazlarda açılmaz hale gelir.")
        }
    }

    private var subtitle: String {
        guard let team = model.appleTeam else { return String(localized: "Apple ID") }
        return team.isFree ? String(localized: "Ücretsiz hesap · \(team.name)") : team.name
    }

    @ViewBuilder private var statusSection: some View {
        switch model.appleLoginState {
        case .failed(let error):
            Section {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Yeniden Giriş Yap…") { router.present(.appleSignIn) }
            }
        case .needsCode:
            Section {
                Label("Apple doğrulama kodu bekliyor.", systemImage: "lock.shield")
                Button("Kodu Gir…") { router.present(.appleSignIn) }
            }
        default:
            EmptyView()
        }
    }
}
