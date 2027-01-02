// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Apple ID and password, then the two-factor code. Closes by itself.
struct SignInSheet: View {
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @FocusState private var focus: Field?

    private enum Field { case email, password, code }

    private var isWorking: Bool { model.signInState == .loggingIn }

    private var canSignIn: Bool { email.contains("@") && !password.isEmpty && !isWorking }

    var body: some View {
        FittedSheet(alignment: .leading, close: close) {
            if case .needsCode(let numbers, let note) = model.signInState {
                codeStep(numbers: numbers, note: note)
            } else {
                credentials
            }
        } actions: {
            if case .needsCode = model.signInState {
                Button("Doğrula", action: submitCode)
                    .buttonStyle(MainButtonStyle())
                    .disabled(code.count != 6)
            } else {
                Button(action: signIn) {
                    if isWorking {
                        ProgressView().tint(.onAccent).accessibilityLabel(Text("Apple'a bağlanılıyor"))
                    } else {
                        Text("Giriş Yap")
                    }
                }
                .buttonStyle(MainButtonStyle())
                .disabled(!canSignIn)
            }
        }
        .onAppear {
            email = model.account?.email ?? ""
            #if DEBUG
            if SampleData.isPlaying { return }
            #endif
            focus = email.isEmpty ? .email : .password
        }
        .onChange(of: model.signInState) { _, state in
            if case .needsCode = state {
                code = ""
                focus = .code
            }
        }
    }

    @ViewBuilder private var credentials: some View {
        SheetText(title: Text("Apple ID ile giriş"),
                  text: model.account == nil ? Text("Parolanız yalnızca Apple'a gönderilir, saklanmaz.")
                      : Text("Apple yeniden giriş istiyor. Parolanız yalnızca Apple'a gönderilir, saklanmaz."))
            .padding(.trailing, 36)
        if case .failed(let error) = model.signInState {
            ProblemNote(problem: PhoneProblem(error), hides: [.signIn]).foregroundStyle(Color.warn).padding(.top, 14)
        }
        VStack(spacing: 12) {
            TextField("Apple ID", text: $email, prompt: prompt("Apple ID"))
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .email)
                .submitLabel(.next)
                .onSubmit { focus = .password }
                .modifier(FieldFrame())
            SecureField("Parola", text: $password, prompt: prompt("Parola"))
                .textContentType(.password)
                .focused($focus, equals: .password)
                .submitLabel(.go)
                .onSubmit(signIn)
                .modifier(FieldFrame())
        }
        .padding(.top, 22)
        .disabled(isWorking)
        Text("Giriş için bir anisette sunucusundan cihaz doğrulama verisi alınır. Bu sunucu IP adresinizi görür; Apple ID'nizi, parolanızı ve kodlarınızı görmez.")
            .font(.footnote)
            .foregroundStyle(Color.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 14)
    }

    @ViewBuilder private func codeStep(numbers: [AppleSMSNumber], note: String?) -> some View {
        SheetText(title: Text("Doğrulama kodu"), text: Text("Apple aygıtlarınızda görünen 6 haneli kodu girin."))
            .padding(.trailing, 36)
        if let note {
            Text(verbatim: note).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
        }
        TextField("Doğrulama kodu", text: $code, prompt: prompt("6 haneli kod"))
            .font(.title2.monospacedDigit())
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .focused($focus, equals: .code)
            .onChange(of: code) { _, value in
                code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                if code.count == 6 { submitCode() }
            }
            .modifier(FieldFrame())
            .padding(.top, 22)
        if !numbers.isEmpty {
            Text("Kod gelmedi mi?").font(.subheadline).foregroundStyle(Color.muted).padding(.top, 14)
            ForEach(numbers) { number in
                Button("\(number.number) numarasına SMS gönder") { Task { await model.requestSMS(number) } }
                    .buttonStyle(TextButtonStyle())
                    .padding(.leading, -12)
            }
        }
    }

    /// The system's placeholder is too pale to read well.
    private func prompt(_ text: LocalizedStringKey) -> Text { Text(text).foregroundStyle(Color.muted) }

    private func signIn() {
        guard canSignIn else { return }
        let password = password
        self.password = ""
        Task { await model.signIn(email: email, password: password) }
    }

    private func submitCode() {
        guard code.count == 6, !isWorking else { return }
        Task { await model.submitCode(code) }
    }
}

/// The frame of a field in a sheet.
struct FieldFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(minHeight: 54)
            .background(Color.fill, in: .rect(cornerRadius: 16, style: .continuous))
    }
}
