// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How to have Shortcuts run `RenewAppsIntent` on fixed days. An app cannot
/// make an automation itself, so this names the steps as Shortcuts does.
struct AutomaticRenewalView: View {
    private static let newAutomation = URL(string: "shortcuts://create-automation")!
    private static let storePage = URL(string: "https://apps.apple.com/app/id915249334")!
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                step(1, "“Günün belirli bir saati”ni seçin", openingDetail)
                step(2, "Saati ve günleri belirleyin", daysDetail)
                step(3, "“Uygulamaları Yenile”yi ekleyin", "Arama alanına Preen yazın.")
            } header: {
                Text("Kestirmeler uygulaması, seçtiğiniz günlerde Preen'i açıp uygulamalarınızı yenileyebilir.")
                    .font(.body)
                    .foregroundStyle(Color.primary)
                    .textCase(nil)
                    .padding(.bottom, 12)
            } footer: {
                Text("O saatte Preen açılır ve yenilemeye başlar. Ekran kilidi açık, Wi-Fi bağlı olmalıdır.")
                    .foregroundStyle(Color.muted)
                    .padding(.top, 4)
            }
            .listRowBackground(Color.fill)
        }
        .quietGroups()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("Kestirmeler'i Aç") {
                openURL(Self.newAutomation) { isOpen in
                    // Shortcuts can be deleted.
                    if !isOpen { openURL(Self.storePage) }
                }
            }
            .buttonStyle(MainButtonStyle())
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color(.systemBackground))
        }
        .navigationTitle("Otomatik Yenileme")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Since iOS 27 an automation starts as an empty shortcut.
    private var openingDetail: LocalizedStringKey? {
        if #available(iOS 27, *) { "Önce “Düzenle”ye, sonra “Otomasyon”a dokunmanız gerekebilir." } else { nil }
    }

    /// Before iOS 27 an automation asks each time unless told otherwise.
    private var daysDetail: LocalizedStringKey {
        if #available(iOS 27, *) {
            "Haftada iki gün yeterlidir."
        } else {
            "Haftada iki gün yeterlidir. “Hemen Çalıştır”ı da seçin."
        }
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(number, format: .number)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color.onAccent)
                .padding(9)
                .background(Color.accentColor, in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.muted) }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
