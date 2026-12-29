// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// Whether the very first start still has to be welcomed.
enum Welcome {
    static let key = "preen.welcomeShown"

    /// Ask before the default sources are added: who has them already used
    /// Preen before there was a welcome.
    static func isNeeded(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: key) == nil {
            defaults.set(defaults.bool(forKey: AppModel.didSeedKey), forKey: key)
        }
        return !defaults.bool(forKey: key)
    }
}

/// What Preen does and the first step, once.
struct WelcomeSheet: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)
            Text("Preen'e Hoş Geldiniz")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 10)
                .padding(.bottom, 28)

            VStack(alignment: .leading, spacing: 20) {
                row("square.and.arrow.down", "Uygulamaları iPhone ve iPad'inize kurun",
                    "Bir IPA dosyasını pencereye sürükleyin ya da kaynaklara göz atın.")
                row("checkmark.seal", "Kendi hesabınızla imzalayın",
                    "Ücretsiz bir Apple ID yeter. Kendi sertifikanızı da kullanabilirsiniz.")
                row("arrow.clockwise", "Süreleri Preen izlesin",
                    "Süresi dolmak üzere olan uygulamaları, cihazınıza ulaşabildiğinde kendiliğinden yeniler.")
                row("iphone.gen3", "iPhone ve iPad'de de yanınızda",
                    "Cihazlar sayfasından Preen'i iPhone veya iPad'inize kurun; Mac'ten uzaktayken de yenileyin.")
            }

            HStack {
                Button("Daha Sonra") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apple ID ile Giriş Yap…") { router.present(.appleSignIn) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(.top, 32)
        }
        .padding(.horizontal, 40)
        .padding(.top, 32)
        .padding(.bottom, 24)
        .frame(width: 500)
        // Also when it makes way for a file that was opened.
        .onDisappear { UserDefaults.standard.set(true, forKey: Welcome.key) }
    }

    private func row(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
