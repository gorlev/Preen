// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Saves sources, settings, certificates, install records and the Library
/// to one encrypted file.
struct BackupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirmation = ""
    @State private var includeIPAs = false
    @State private var isWorking = false
    @State private var progress = 0.0
    @State private var errorText: String?
    @State private var savedURL: URL?
    @State private var task: Task<Void, Never>?

    static let minimumPasswordLength = 8

    private var ipaBytes: Int64 { model.libraryIPABytes }

    private var passwordProblem: String? {
        if password.isEmpty { return nil }
        if password.count < Self.minimumPasswordLength {
            return String(localized: "Parola en az \(Self.minimumPasswordLength) karakter olmalı.")
        }
        if !confirmation.isEmpty && confirmation != password {
            return String(localized: "Parolalar eşleşmiyor.")
        }
        return nil
    }

    private var canSave: Bool {
        password.count >= Self.minimumPasswordLength && confirmation == password && !isWorking
    }

    var body: some View {
        VStack(spacing: 0) {
            if let savedURL {
                finished(savedURL)
            } else {
                form
            }
        }
        .frame(width: 500)
        .noInitialFocus()
        .onDisappear { task?.cancel() }
    }

    private var form: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    SecureField("Parola", text: $password, prompt: Text("En az 8 karakter"))
                    SecureField("Parolayı doğrulayın", text: $confirmation)
                } header: {
                    Text("Yedekle")
                } footer: {
                    if let problem = errorText ?? passwordProblem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Text("Yedek; kaynaklarınızı, ayarlarınızı, sertifikalarınızı ve parolalarını, kurulum kayıtlarınızı ve kütüphanenizi içerir. Sertifikalar içerdiği için bu parolayla şifrelenir; parolayı unutursanız yedek açılamaz. Apple ID parolanız yedeğe eklenmez.")
                    }
                }

                Section {
                    Toggle("İndirilen IPA dosyalarını da ekle", isOn: $includeIPAs)
                        .disabled(ipaBytes == 0)
                } footer: {
                    if ipaBytes == 0 {
                        Text("Kütüphanede indirilmiş IPA dosyası yok.")
                    } else {
                        Text("Yedeğe yaklaşık \(ByteCountFormatter.string(fromByteCount: ipaBytes, countStyle: .file)) eklenir. Kapalıyken uygulamalar kütüphanede kalır ve kaynaklarından yeniden indirilebilir.")
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent()
            .disabled(isWorking)

            HStack {
                if isWorking {
                    HStack {
                        ProgressView(value: progress).frame(width: 120)
                        Text("Yedekleniyor…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                Button("Vazgeç") {
                    task?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Yedekle…") { chooseDestination() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(20)
        }
    }

    private func finished(_ url: URL) -> some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Label(url.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.multicolor)
                } header: {
                    Text("Yedek kaydedildi")
                } footer: {
                    Text("Diğer Mac'te Dosya > Yedeği Geri Yükle… komutunu seçip bu dosyayı ve parolasını girin.")
                }
            }
            .formStyle(.grouped)
            .fitsContent()

            HStack {
                Button("Finder'da Göster") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Spacer()
                Button("Bitti") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .dismissesOnEscape { dismiss() }
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.preenBackup]
        panel.canCreateDirectories = true
        let day = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = String(localized: "Preen Yedeği \(day)") + "." + BackupFormat.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save(to: url)
    }

    private func save(to url: URL) {
        errorText = nil
        isWorking = true
        progress = 0
        let secret = password
        task = Task {
            do {
                try await model.createBackup(at: url, password: secret, includeIPAs: includeIPAs) { value in
                    Task { @MainActor in progress = value }
                }
                password = ""
                confirmation = ""
                savedURL = url
            } catch is CancellationError {
            } catch {
                errorText = describe(error)
            }
            isWorking = false
        }
    }
}

/// Opens a backup, shows what it holds and restores the chosen parts.
struct RestoreSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var fileURL: URL?
    @State private var password = ""
    @State private var manifest: BackupManifest?
    @State private var selection = BackupRestoreSelection()
    @State private var isWorking = false
    @State private var progress = 0.0
    @State private var errorText: String?
    @State private var result: BackupRestoreResult?
    @State private var choosingFile = false

    init(fileURL: URL? = nil, previewManifest: BackupManifest? = nil) {
        _fileURL = State(initialValue: fileURL)
        _manifest = State(initialValue: previewManifest)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let result {
                finished(result)
            } else if let manifest {
                summary(manifest)
            } else {
                unlock
            }
        }
        .frame(width: 500)
        .noInitialFocus()
    }

    // MARK: Step 1: file and password

    private var unlock: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Yedek dosyası") {
                        HStack(spacing: 8) {
                            if let fileURL {
                                Label(fileURL.lastPathComponent, systemImage: "doc")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(fileURL.lastPathComponent)
                            } else {
                                Text("Seçilmedi").foregroundStyle(.secondary)
                            }
                            Button("Seç…") { choosingFile = true }
                        }
                    }
                    SecureField("Parola", text: $password)
                        .onSubmit { open() }
                } header: {
                    Text("Yedeği Geri Yükle")
                } footer: {
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Text("Yedeği oluştururken belirlediğiniz parolayı girin.")
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent()
            .disabled(isWorking)
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.preenBackup]) { picked in
                if case .success(let url) = picked {
                    fileURL = url
                    errorText = nil
                }
            }

            HStack {
                if isWorking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Açılıyor…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                Button("Vazgeç") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Aç") { open() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(fileURL == nil || password.isEmpty || isWorking)
            }
            .padding(20)
        }
    }

    private func open() {
        guard let fileURL, !password.isEmpty, !isWorking else { return }
        errorText = nil
        isWorking = true
        let secret = password
        Task {
            do {
                let manifest = try await AppModel.readBackupManifest(at: fileURL, password: secret)
                selection = BackupRestoreSelection(
                    sources: !manifest.sourceURLs.isEmpty,
                    settings: manifest.settings.count > 0,
                    certificates: !manifest.certificates.isEmpty,
                    installs: !manifest.installRecords.isEmpty,
                    library: !manifest.library.isEmpty)
                self.manifest = manifest
            } catch {
                errorText = describe(error)
            }
            isWorking = false
        }
    }

    // MARK: Step 2: what to restore

    private func summary(_ manifest: BackupManifest) -> some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    choice("Kaynaklar", detail: String(localized: "\(manifest.sourceURLs.count) kaynak"),
                           isOn: $selection.sources, available: !manifest.sourceURLs.isEmpty)
                    choice("Ayarlar", detail: String(localized: "\(manifest.settings.count) ayar"),
                           isOn: $selection.settings, available: manifest.settings.count > 0)
                    choice("Sertifikalar", detail: String(localized: "\(manifest.certificates.count) sertifika"),
                           isOn: $selection.certificates, available: !manifest.certificates.isEmpty)
                    choice("Kurulum kayıtları",
                           detail: String(localized: "\(manifest.installRecords.count) kurulum"),
                           isOn: $selection.installs, available: !manifest.installRecords.isEmpty)
                    choice("Kütüphane", detail: libraryDetail(manifest),
                           isOn: $selection.library, available: !manifest.library.isEmpty)
                } header: {
                    Text("Geri Yüklenecekler")
                } footer: {
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Text("\(manifest.createdAt.formatted(date: .long, time: .shortened)) tarihli yedek. Bu Mac'te zaten olan öğeler korunur, yalnızca eksikler eklenir. Apple ID ile imzalıyorsanız yeniden giriş yapmanız gerekir.")
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent()
            .disabled(isWorking)

            HStack {
                if isWorking {
                    HStack {
                        ProgressView(value: progress).frame(width: 120)
                        Text("Geri yükleniyor…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                Button("Vazgeç") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button("Geri Yükle") { restore(manifest) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.isEmpty || isWorking)
            }
            .padding(20)
        }
    }

    private func choice(_ title: LocalizedStringKey, detail: String, isOn: Binding<Bool>,
                        available: Bool) -> some View {
        Toggle(isOn: available ? isOn : .constant(false)) {
            Text(title)
            Text(detail)
        }
        .toggleStyle(.checkbox)
        .disabled(!available)
    }

    private func libraryDetail(_ manifest: BackupManifest) -> String {
        let apps = String(localized: "\(manifest.library.count) uygulama")
        return manifest.includesIPAFiles ? String(localized: "\(apps), IPA dosyalarıyla") : apps
    }

    private func restore(_ manifest: BackupManifest) {
        guard let fileURL else { return }
        errorText = nil
        isWorking = true
        progress = 0
        let secret = password
        let chosen = selection
        Task {
            do {
                let outcome = try await model.restoreBackup(at: fileURL, password: secret, manifest: manifest,
                                                            selection: chosen) { value in
                    Task { @MainActor in progress = value }
                }
                password = ""
                result = outcome
            } catch {
                errorText = describe(error)
            }
            isWorking = false
        }
    }

    // MARK: Step 3: done

    private func finished(_ result: BackupRestoreResult) -> some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Kaynaklar", value: String(localized: "\(result.sources) eklendi"))
                    LabeledContent("Sertifikalar", value: String(localized: "\(result.certificates) eklendi"))
                    LabeledContent("Kurulum kayıtları", value: String(localized: "\(result.installs) eklendi"))
                    LabeledContent("Kütüphane", value: String(localized: "\(result.libraryApps) eklendi"))
                    LabeledContent("Ayarlar", value: result.settings
                                   ? String(localized: "Uygulandı") : String(localized: "Değişmedi"))
                } header: {
                    Text("Geri yükleme tamamlandı")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(result.failures, id: \.self) { failure in
                            Label(failure, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        if result.languageChanged {
                            Text("Dil değişikliği Preen yeniden açılınca uygulanır.")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent()

            HStack {
                Spacer()
                if result.languageChanged {
                    Button("Yeniden Aç") { AppRelauncher.relaunch() }
                }
                Button("Bitti") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .dismissesOnEscape { dismiss() }
    }
}

/// The Backup tab in Settings: the same two actions as the File menu.
struct BackupSettingsTab: View {
    @State private var showsBackup = false
    @State private var showsRestore = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Yedek") {
                    HStack {
                        Button("Yedekle…") { showsBackup = true }
                        Button("Yedeği Geri Yükle…") { showsRestore = true }
                    }
                }
            } footer: {
                Text("Kaynaklarınızı, ayarlarınızı, sertifikalarınızı, kurulum kayıtlarınızı ve kütüphanenizi parolayla şifrelenmiş tek bir dosyaya kaydedin ve başka bir Mac'te geri yükleyin.")
            }
        }
        .formStyle(.grouped)
        .fitsContent()
        .sheet(isPresented: $showsBackup) { BackupSheet() }
        .sheet(isPresented: $showsRestore) { RestoreSheet() }
    }
}
