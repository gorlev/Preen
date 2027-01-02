// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// Both files and the password of a certificate.
struct AddCertificateSheet: View {
    /// Kept apart from those for this phone.
    var isForAppleTV = false
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @State private var p12: PickedFile?
    @State private var profile: PickedFile?
    @State private var password = ""
    @State private var problem: PhoneProblem?
    @State private var isWorking = false

    private var canAdd: Bool { p12 != nil && profile != nil && !isWorking }

    var body: some View {
        FittedSheet(alignment: .leading, close: close) {
            SheetText(title: Text("Sertifika ekle"),
                      text: Text("Dosyalar ve parola yalnızca bu iPhone'da saklanır."))
                .padding(.trailing, 36)
            VStack(spacing: 12) {
                FileField(title: "Sertifika (.p12)", types: [.pkcs12], file: $p12, problem: $problem)
                FileField(title: "Profil (.mobileprovision)", types: [.data], file: $profile, problem: $problem)
                SecureField("Sertifika parolası", text: $password,
                            prompt: Text("Sertifika parolası").foregroundStyle(Color.muted))
                    // Not an account: iOS should not offer to save it.
                    .textContentType(.oneTimeCode)
                    .submitLabel(.done)
                    .modifier(FieldFrame())
            }
            .padding(.top, 22)
            .disabled(isWorking)
            if let problem {
                ProblemNote(problem: problem, hides: [.openCertificates]).font(.subheadline).foregroundStyle(Color.warn).padding(.top, 14)
            }
        } actions: {
            Button(action: add) {
                if isWorking { ProgressView().tint(.onAccent) } else { Text("Ekle") }
            }
            .buttonStyle(MainButtonStyle())
            .disabled(!canAdd)
        }
        .onChange(of: password) { problem = nil }
        #if DEBUG
        .onAppear {
            guard SampleScreen.requested == .addcertificate else { return }
            p12 = PickedFile(name: "Dağıtım.p12", data: Data())
            problem = PhoneProblem(certificate: .otherPhone, details: "UDID: 00000000-0000000000000000")
        }
        #endif
    }

    private func add() {
        guard let p12, let profile, !isWorking else { return }
        (isWorking, problem) = (true, nil)
        Task {
            do {
                if isForAppleTV {
                    try await model.appleTVs.addCertificate(p12: p12.data, password: password, profile: profile.data, now: model.now())
                } else {
                    try await model.addCertificate(p12: p12.data, password: password, profile: profile.data)
                }
                close()
            } catch {
                problem = .from(error)
            }
            isWorking = false
        }
    }
}

/// Looks like a text field, holds a file.
private struct FileField: View {
    let title: LocalizedStringKey
    let types: [UTType]
    @Binding var file: PickedFile?
    @Binding var problem: PhoneProblem?
    @State private var isPicking = false

    var body: some View {
        Button { isPicking = true } label: {
            HStack(spacing: 12) {
                if let file {
                    Text(verbatim: file.name).foregroundStyle(Color.primary)
                } else {
                    Text(title).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: file == nil ? "folder" : "checkmark")
                    .foregroundStyle(file == nil ? Color.muted : .accentColor)
                    .accessibilityHidden(true)
            }
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .modifier(FieldFrame())
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: file?.name ?? ""))
        .fileImporter(isPresented: $isPicking, allowedContentTypes: types) { result in
            guard case .success(let url) = result else { return }
            Task {
                do {
                    file = try await Task.detached { try PickedFile.read(url) }.value
                    problem = nil
                } catch {
                    problem = .from(error)
                }
            }
        }
    }
}

/// Before a signing certificate is requested from Apple.
struct CreateCertificateSheet: View {
    let answer: (Bool) -> Void

    var body: some View {
        FittedSheet(alignment: .leading, close: { answer(false) }) {
            SheetText(title: Text("İmza sertifikası oluşturulsun mu?"),
                      text: Text("Uygulamaları imzalamak için Apple ID hesabınızda bir sertifika gerekiyor ve bu iPhone'da yok. Preen yenisini oluşturur; anahtarı yalnızca bu iPhone'da kalır. Var olan sertifikalara ve kurulu uygulamalara dokunulmaz."))
                .padding(.trailing, 36)
            Text("Preen'i bir Mac'te de kullanıyorsanız vazgeçin ve önce iPhone'u o Mac'e bağlayın. Böylece ikisi aynı sertifikayı kullanır.")
                .font(.footnote)
                .foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
        } actions: {
            Button("Sertifika Oluştur") { answer(true) }.buttonStyle(MainButtonStyle())
        }
    }
}
