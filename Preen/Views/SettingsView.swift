// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import ServiceManagement

struct SettingsView: View {
    private enum Tab { case general, refresh, backup, about }
    @State private var tab: Tab = SnapshotMode.page == "settingsRefresh" ? .refresh : .general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsTab()
                .tabItem { Label("Genel", systemImage: "gearshape") }
                .tag(Tab.general)
            RefreshSettingsTab()
                .tabItem { Label("Yenileme", systemImage: "arrow.triangle.2.circlepath") }
                .tag(Tab.refresh)
            BackupSettingsTab()
                .tabItem { Label("Yedek", systemImage: "externaldrive") }
                .tag(Tab.backup)
            AboutSettingsTab()
                .tabItem { Label("Hakkında", systemImage: "info.circle") }
                .tag(Tab.about)
        }
        .frame(width: 520)
        .noInitialFocus()
    }
}

private struct GeneralSettingsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(AppUpdater.self) private var updater
    @State private var language = LanguageChoice.current
    @State private var showRestartPrompt = false
    @AppStorage(AppleIDSettings.anisetteKey) private var anisetteServer = ""

    var body: some View {
        @Bindable var updater = updater
        Form {
            Section {
                Picker("Varsayılan sertifika", selection: Binding(
                    get: { model.defaultCertificate?.id },
                    set: { model.defaultCertificateID = $0 })) {
                    if model.certificates.isEmpty {
                        Text("Sertifika yok").tag(Optional<UUID>.none)
                    }
                    ForEach(model.certificates) { cert in
                        Text(cert.name).tag(Optional(cert.id))
                    }
                }
                .disabled(model.certificates.isEmpty)
            } header: {
                Text("İmzalama")
            } footer: {
                Text("Kurulum penceresi önce bu sertifikayı seçer.")
            }

            Section {
                TextField("Anisette sunucusu", text: $anisetteServer,
                          prompt: Text(verbatim: AppleIDSettings.defaultAnisetteServers[0]))
                    .onSubmit { model.configureAppleID() }
            } header: {
                Text("Apple ID")
            } footer: {
                Text("Mac'iniz cihaz doğrulama verisini kendisi üretemediğinde Apple ID girişi bu sunucuyu kullanır. Boş bırakırsanız varsayılan sunucular kullanılır. Sunucu Apple ID'nizi ve parolanızı görmez.")
            }

            Section {
                Picker("Dil", selection: $language) {
                    Text("Sistem").tag(LanguageChoice.system)
                    Divider()
                    // Each language is shown in its own name, so people can find
                    // theirs whatever the current language is.
                    ForEach(LanguageChoice.languages, id: \.self) { choice in
                        Text(verbatim: choice.nativeName).tag(choice)
                    }
                }
                .onChange(of: language) { _, new in
                    new.apply()
                    showRestartPrompt = true
                }
            } footer: {
                Text("Dil değişikliği Preen yeniden açılınca uygulanır.")
            }

            Section {
                Toggle("Yeni Preen sürümlerini otomatik denetle", isOn: $updater.automaticallyChecksForUpdates)
                LabeledContent {
                    Button("Şimdi Denetle") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                } label: {
                    Text(verbatim: "Preen \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                }
            } header: {
                Text("Preen Güncellemeleri")
            } footer: {
                Text("Preen günde bir kez yeni sürümünü denetler, bulunca bildirim gönderir ve kurmadan önce size sorar. Güncellemeler yüklenmeden önce imzaları doğrulanır.")
            }
        }
        .formStyle(.grouped)
        .fitsContent()
        .alert("Preen yeniden açılsın mı?", isPresented: $showRestartPrompt) {
            Button("Yeniden Aç") { AppRelauncher.relaunch() }
            Button("Sonra", role: .cancel) {}
        } message: {
            Text("Yeni dil, Preen yeniden açıldığında kullanılır.")
        }
    }
}

/// Automatic refresh, the menu bar extra and opening at login.
private struct RefreshSettingsTab: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AutoRefreshSettings.enabledKey) private var isEnabled = true
    @AppStorage(AutoRefreshSettings.daysBeforeKey) private var daysBefore = 2
    @AppStorage(AutoRefreshSettings.menuBarKey) private var showsMenuBarExtra = true
    @AppStorage(UpdateSettings.enabledKey) private var checksUpdates = true
    @AppStorage(UpdateSettings.notifyKey) private var notifiesUpdates = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    @AppStorage(DockVisibility.key) private var dockVisibility = DockVisibility.whileWindowOpen
    @State private var notificationsDenied = false

    var body: some View {
        Form {
            Section {
                Toggle("Kurulumları otomatik yenile", isOn: $isEnabled)
                    .onChange(of: isEnabled) { _, on in
                        if on {
                            model.requestRefreshNotifications()
                            Task { await model.refreshDueInstalls() }
                        }
                    }
                Stepper(value: $daysBefore, in: 1...6) {
                    Text("Süre dolmadan \(daysBefore) gün önce")
                }
                .disabled(!isEnabled)
            } footer: {
                Text("Preen, süresi dolmak üzere olan uygulamaları cihaz bağlıyken daha uzun süreli bir sertifikayla yeniden imzalayıp kurar. Ücretsiz hesapta Xcode'un her hafta yenilediği profili Preen'e içe aktarmanız yeterlidir.")
            }

            Section {
                Toggle("Kaynaklardaki güncellemeleri denetle", isOn: $checksUpdates)
                    .onChange(of: checksUpdates) { _, _ in Task { await model.findUpdates() } }
                Toggle("Güncelleme çıkınca bildirim gönder", isOn: $notifiesUpdates)
                    .disabled(!checksUpdates)
                    .onChange(of: notifiesUpdates) { _, on in
                        if on { Task { await askForNotifications() } }
                    }
                if notificationsDenied && checksUpdates && notifiesUpdates {
                    LabeledContent {
                        Button("Bildirim Ayarlarını Aç…") { openNotificationSettings() }
                    } label: {
                        Label("macOS, Preen bildirimlerini engelliyor", systemImage: "bell.slash.fill")
                            .foregroundStyle(.orange)
                    }
                }
                LabeledContent("Kaynaklar") {
                    Button("Şimdi Denetle") { Task { await model.checkForUpdatesNow() } }
                        .disabled(!checksUpdates || model.isRefreshing)
                }
            } header: {
                Text("Güncellemeler")
            } footer: {
                Text("Preen kaynakları birkaç saatte bir yeniler ve kütüphanenizdeki uygulamaların yeni sürümlerini bildirir. Güncellemeler siz onaylamadan kurulmaz.")
            }

            Section {
                Toggle("Menü çubuğunda göster", isOn: $showsMenuBarExtra)
                Picker("Dock'ta göster", selection: $dockVisibility) {
                    Text("Pencere açıkken").tag(DockVisibility.whileWindowOpen)
                    Text("Her zaman").tag(DockVisibility.always)
                    Text("Hiçbir zaman").tag(DockVisibility.never)
                }
                .disabled(!showsMenuBarExtra)
                Toggle("Oturum açıldığında başlat", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, on in setOpensAtLogin(on) }
            } footer: {
                if let loginItemError {
                    Label(loginItemError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Text("Menü çubuğu simgesi açıkken pencere kapansa da Preen arka planda çalışır ve yenilemeleri yapar.")
                }
            }
        }
        .formStyle(.grouped)
        .fitsContent()
        .task { await updateNotificationStatus() }
        // Back from System Settings, where it may have changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await updateNotificationStatus() }
        }
    }

    private func updateNotificationStatus() async {
        guard !SnapshotMode.isActive else { return }
        notificationsDenied = await Notifier.shared.isDenied()
    }

    private func askForNotifications() async {
        await Notifier.shared.requestPermission()
        await updateNotificationStatus()
    }

    private func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = describe(error)
            opensAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct AboutSettingsTab: View {
    @Environment(\.openWindow) private var openWindow
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Sürüm", value: version)
                LabeledContent("İmzalama", value: "zsign")
                LabeledContent("Cihaz iletişimi", value: "idevice")
                LabeledContent("Lisans", value: "GPL-3.0")
                LabeledContent("Diğer yazılımlar") {
                    Button("Üçüncü Taraf Lisansları") { openWindow(id: LicensesWindow.id) }
                }
            } footer: {
                Text("Preen, kendi sertifikanızla iOS ve tvOS cihazlarına uygulama yüklemeniz için bir geliştirici aracıdır.")
            }
        }
        .formStyle(.grouped)
        .fitsContent()
    }
}

/// Relaunches the app: schedules a fresh `open` after this instance quits.
enum AppRelauncher {
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path is passed as an argument, never spliced into the script.
        task.arguments = ["-c", "sleep 0.4; open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

/// Per-app language override via the standard `AppleLanguages` default. Takes
/// effect on next launch.
enum LanguageChoice: Hashable {
    case system
    case language(String)

    /// The app's localizations, in the order the picker lists them.
    static let languages: [LanguageChoice] = ["tr", "en", "de", "es", "fr"].map { .language($0) }

    static var current: LanguageChoice {
        guard let langs = UserDefaults.standard.array(forKey: "AppleLanguages") as? [String],
              let first = langs.first else { return .system }
        return languages.first { choice in
            if case .language(let code) = choice { return first.hasPrefix(code) }
            return false
        } ?? .system
    }

    /// The language's name in that language ("Deutsch", "Français").
    var nativeName: String {
        guard case .language(let code) = self else { return "" }
        let name = Locale(identifier: code).localizedString(forLanguageCode: code) ?? code
        return name.prefix(1).uppercased(with: Locale(identifier: code)) + name.dropFirst()
    }

    func apply() {
        let defaults = UserDefaults.standard
        switch self {
        case .system: defaults.removeObject(forKey: "AppleLanguages")
        case .language(let code): defaults.set([code], forKey: "AppleLanguages")
        }
    }
}
