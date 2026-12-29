// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// How to have Shortcuts renew the apps on fixed days. An app cannot make an
/// automation itself. Since iOS 27 a shared shortcut brings its own along, but
/// turned off; before, it is made by hand and runs `RenewAppsIntent`.
struct AutomaticRenewalView: View {
    var body: some View {
        Group {
            if #available(iOS 27, *) { SharedShortcutSteps() } else { ManualSteps() }
        }
        .navigationTitle("Otomatik Yenileme")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One step at a time: its button opens Shortcuts at the right place, and the
/// next step is ready when Preen comes back to the front.
private struct SharedShortcutSteps: View {
    @AppStorage(ShortcutSetup.key) private var setup = ShortcutSetup.add
    @State private var opened: ShortcutSetup?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        StepPage(introduction: introduction, button: button, url: setup.url) {
            opened = setup
        } steps: {
            step(.add, "Kestirmeyi ekleyin", "“Kestirme Ekle”ye dokunun, sonra Preen'e dönün.")
            step(.turnOn, "Otomasyonu açın", "Gerekirse “Düzenle”ye dokunun. Saatin yanındaki oka dokunup “Etkin”i açın, sonra Preen'e dönün.")
            step(.run, "Bir kez çalıştırın", "Preen'i açmasına izin verin. Bir daha sormaz.")
        }
        .onChange(of: scenePhase) {
            guard scenePhase == .active, let step = opened else { return }
            opened = nil
            if step == setup { withAnimation(.snappy) { setup = step.afterReturning } }
        }
    }

    private var introduction: LocalizedStringKey {
        setup == .finished
            ? "Otomatik yenileme hazır. Saati ve günleri kestirmede değiştirebilirsiniz."
            : "Hazır kestirme, üç günde bir saat 20:00'de Preen'i açıp uygulamalarınızı yeniler."
    }

    private var button: LocalizedStringKey {
        switch setup {
        case .add: "Kestirmeyi Ekle"
        case .turnOn, .finished: "Kestirmeyi Aç"
        case .run: "Kestirmeyi Çalıştır"
        }
    }

    private func step(_ step: ShortcutSetup, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        Button {
            withAnimation(.snappy) { setup = step }
        } label: {
            StepRow(number: step.rawValue + 1, title: title, detail: step == setup ? detail : nil,
                    state: step == setup ? .current : step.rawValue < setup.rawValue ? .done : .upcoming)
        }
        .buttonStyle(.plain)
    }
}

private struct ManualSteps: View {
    var body: some View {
        StepPage(introduction: "Kestirmeler uygulaması, seçtiğiniz günlerde Preen'i açıp uygulamalarınızı yenileyebilir.",
                 button: "Kestirmeler'i Aç", url: URL(string: "shortcuts://create-automation")!) {
            StepRow(number: 1, title: "“Günün belirli bir saati”ni seçin")
            StepRow(number: 2, title: "Saati ve günleri belirleyin", detail: "Haftada iki gün yeterlidir. “Hemen Çalıştır”ı da seçin.")
            StepRow(number: 3, title: "“Uygulamaları Yenile”yi ekleyin", detail: "Arama alanına Preen yazın.")
        }
    }
}

private struct StepPage<Steps: View>: View {
    private static var storePage: URL { URL(string: "https://apps.apple.com/app/id915249334")! }
    let introduction: LocalizedStringKey
    let button: LocalizedStringKey
    let url: URL
    var willOpen: () -> Void = {}
    @ViewBuilder let steps: Steps
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                steps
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
            Button(button) {
                willOpen()
                openURL(url) { isOpen in
                    // Shortcuts can be deleted.
                    if !isOpen { openURL(Self.storePage) }
                }
            }
            .buttonStyle(MainButtonStyle())
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color(.systemBackground))
        }
    }
}

private struct StepRow: View {
    enum Progress { case done, current, upcoming }
    let number: Int
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var state = Progress.current

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(number, format: .number)
                .monospacedDigit()
                .opacity(state == .done ? 0 : 1)
                .overlay { if state == .done { Image(systemName: "checkmark") } }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(state == .current ? Color.onAccent : state == .done ? Color.accentColor : Color.muted)
                .padding(9)
                .background(state == .current ? Color.accentColor : Color.muted.opacity(0.2), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(state == .upcoming ? Color.muted : Color.primary)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.muted) }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .done ? Text("Tamamlandı") : Text(verbatim: ""))
    }
}
