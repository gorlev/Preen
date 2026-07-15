// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("autoResign") private var autoResign = true
    @AppStorage("installAfterSign") private var installAfterSign = true
    @State private var language = LanguageChoice.current
    @State private var showRestartPrompt = false

    var body: some View {
        TabView {
            Form {
                Section("İmzalama") {
                    Picker("Varsayılan sertifika", selection: Binding(
                        get: { model.defaultCertificateID },
                        set: { model.defaultCertificateID = $0 })) {
                        Text("Yok").tag(Optional<UUID>.none)
                        ForEach(model.certificates) { cert in
                            Text(cert.name).tag(Optional(cert.id))
                        }
                    }
                    Toggle("Süresi dolan sertifikaları otomatik yeniden imzala", isOn: $autoResign)
                    Toggle("İmzaladıktan sonra cihaza kur", isOn: $installAfterSign)
                }

                Section {
                    Picker("Dil", selection: $language) {
                        Text("Sistem").tag(LanguageChoice.system)
                        Text("Türkçe").tag(LanguageChoice.turkish)
                        Text("English").tag(LanguageChoice.english)
                    }
                    .onChange(of: language) { _, new in
                        new.apply()
                        showRestartPrompt = true
                    }
                } header: {
                    Text("Dil")
                } footer: {
                    Text("Değişiklik uygulamayı yeniden başlatınca geçerli olur.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Genel", systemImage: "gearshape") }

            Form {
                Section("Preen Hakkında") {
                    LabeledContent("Sürüm", value: "0.1.0")
                    LabeledContent("Backend", value: "zsign + idevice")
                }
                Section {
                    Text("Preen, kendi sertifikanla iOS/tvOS cihazlarına uygulama sideload etmen için bir geliştirici aracıdır.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Hakkında", systemImage: "info.circle") }
        }
        .alert("Yeniden başlat", isPresented: $showRestartPrompt) {
            Button("Şimdi Yeniden Başlat") { AppRelauncher.relaunch() }
            Button("Sonra", role: .cancel) { }
        } message: {
            Text("Dil değişikliğinin uygulanması için Preen'in yeniden başlatılması gerekiyor.")
        }
    }
}

/// Relaunches the app: schedules a fresh `open` after this instance quits.
enum AppRelauncher {
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.4; open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}

/// Per-app language override via the standard `AppleLanguages` default. Takes
/// effect on next launch.
enum LanguageChoice: Hashable {
    case system, turkish, english

    static var current: LanguageChoice {
        guard let langs = UserDefaults.standard.array(forKey: "AppleLanguages") as? [String],
              let first = langs.first else { return .system }
        if first.hasPrefix("tr") { return .turkish }
        if first.hasPrefix("en") { return .english }
        return .system
    }

    func apply() {
        let defaults = UserDefaults.standard
        switch self {
        case .system: defaults.removeObject(forKey: "AppleLanguages")
        case .turkish: defaults.set(["tr"], forKey: "AppleLanguages")
        case .english: defaults.set(["en"], forKey: "AppleLanguages")
        }
    }
}
