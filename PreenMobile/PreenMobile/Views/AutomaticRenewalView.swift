// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How to have Shortcuts renew the apps on fixed days. An app cannot make an
/// automation itself. Since iOS 27 a shared shortcut brings its own along, but
/// turned off; before, it is made by hand and runs `RenewAppsIntent`.
struct AutomaticRenewalView: View {
    /// Opens `preen://renew` every three days at 20:00. Preen's own action would
    /// not do: its bundle id differs for each Apple account.
    private static let sharedShortcut = URL(string: "https://www.icloud.com/shortcuts/4d7ca68deeac4019a514d77dc80dbbfc")!
    private static let addedShortcut = URL(string: "shortcuts://open-shortcut?name=Preen")!
    private static let newAutomation = URL(string: "shortcuts://create-automation")!
    private static let storePage = URL(string: "https://apps.apple.com/app/id915249334")!
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                if hasSharedAutomations {
                    step(1, "Kestirmeyi ekleyin", "Aşağıdaki düğmeye, sonra “Kestirme Ekle”ye dokunun.")
                    step(2, "Otomasyonu açın", "Gerekirse “Düzenle”ye dokunun. Saatin yanındaki oka dokunup “Etkin”i açın; saati ve günleri de orada değiştirebilirsiniz.") {
                        Button("Kestirmeyi Aç") { open(Self.addedShortcut) }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.borderless)
                            .padding(.top, 8)
                    }
                    step(3, "Bir kez çalıştırın", "Oynat düğmesine dokunup Preen'i açmasına izin verin. Bir daha sormaz.")
                } else {
                    step(1, "“Günün belirli bir saati”ni seçin", nil)
                    step(2, "Saati ve günleri belirleyin", "Haftada iki gün yeterlidir. “Hemen Çalıştır”ı da seçin.")
                    step(3, "“Uygulamaları Yenile”yi ekleyin", "Arama alanına Preen yazın.")
                }
            } header: {
                Text(introduction)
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
            Button(hasSharedAutomations ? "Kestirmeyi Ekle" : "Kestirmeler'i Aç") {
                open(hasSharedAutomations ? Self.sharedShortcut : Self.newAutomation)
            }
            .buttonStyle(MainButtonStyle())
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color(.systemBackground))
        }
        .navigationTitle("Otomatik Yenileme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var hasSharedAutomations: Bool {
        if #available(iOS 27, *) { true } else { false }
    }

    private var introduction: LocalizedStringKey {
        hasSharedAutomations
            ? "Hazır kestirme, üç günde bir saat 20:00'de Preen'i açıp uygulamalarınızı yeniler."
            : "Kestirmeler uygulaması, seçtiğiniz günlerde Preen'i açıp uygulamalarınızı yenileyebilir."
    }

    private func open(_ url: URL) {
        openURL(url) { isOpen in
            // Shortcuts can be deleted.
            if !isOpen { openURL(Self.storePage) }
        }
    }

    private func step(
        _ number: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey?,
        @ViewBuilder link: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(number, format: .number)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color.onAccent)
                .padding(9)
                .background(Color.accentColor, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.muted) }
                }
                .accessibilityElement(children: .combine)
                link()
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 6)
    }
}
