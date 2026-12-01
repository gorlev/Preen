// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Says once what opening with JIT does, the first time someone asks for it,
/// so the button can stay small without leaving people guessing.
enum JITIntro {
    static let key = "preen.jitIntroShown"

    static var isShown: Bool { UserDefaults.standard.bool(forKey: key) }

    /// Opening an app with JIT, held while the explanation is on screen.
    struct Request: Identifiable {
        let id = UUID()
        let run: () -> Void
    }

    static var message: String {
        String(localized: "JIT, emülatörler ve sanal makineler gibi kodu çalışırken derleyen uygulamaların hızlı çalışmasını sağlar. Preen uygulamayı cihazda açar ve JIT'i etkinleştirir. JIT yalnızca o açılış için geçerlidir: uygulamayı ana ekrandan açarsanız JIT olmaz, bu yüzden her seferinde Preen'den açın.")
    }
}

extension View {
    /// Shows the JIT explanation for `request`, then runs it on Continue.
    func jitIntro(_ request: Binding<JITIntro.Request?>) -> some View {
        modifier(JITIntroModifier(request: request))
    }
}

private struct JITIntroModifier: ViewModifier {
    @AppStorage(JITIntro.key) private var shown = false
    @Binding var request: JITIntro.Request?

    func body(content: Content) -> some View {
        content.alert(
            "JIT ile Açma",
            isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
            presenting: request
        ) { request in
            Button("JIT ile Aç") {
                shown = true
                request.run()
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text(JITIntro.message)
        }
    }
}

/// Shows the result of the last JIT attempt, wherever it was started.
struct JITReportAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert(model.jitReport?.title ?? "", isPresented: Binding(
            get: { model.jitReport != nil }, set: { if !$0 { model.jitReport = nil } })) {
            Button("Tamam", role: .cancel) {}
        } message: { Text(model.jitReport?.message ?? "") }
    }
}
