// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// What an install sheet is operating on: an app from a source (needs a version
/// choice and a download) or an already-local library app / imported IPA.
enum InstallTarget: Identifiable {
    case store(StoreApp, sourceName: String?)
    case local(LibraryApp)

    var id: UUID {
        switch self {
        case .store(let app, _): return app.id
        case .local(let app): return app.id
        }
    }

    var name: String {
        switch self {
        case .store(let a, _): return a.name
        case .local(let a): return a.name
        }
    }
    var developerName: String {
        switch self {
        case .store(let a, _): return a.developerName
        case .local(let a): return a.developerName
        }
    }
    var bundleIdentifier: String {
        switch self {
        case .store(let a, _): return a.bundleIdentifier
        case .local(let a): return a.bundleIdentifier
        }
    }
    var iconURL: URL? {
        switch self {
        case .store(let a, _): return a.iconURL
        case .local(let a): return a.iconURL
        }
    }
    var iconSymbol: String {
        switch self {
        case .store(let a, _): return a.iconSymbol
        case .local(let a): return a.iconSymbol
        }
    }
    var tintHex: String {
        switch self {
        case .store(let a, _): return a.tintHex
        case .local(let a): return a.tintHex
        }
    }
    /// Selectable versions (source apps only); nil for local IPAs.
    var versions: [AppVersion]? {
        if case .store(let a, _) = self { return a.versions }
        return nil
    }
}

/// Configure and kick off a sign-and-install: pick version (source apps only),
/// certificate and target device.
struct InstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    let target: InstallTarget
    @AppStorage("preen.lastDeviceUDID") private var lastDeviceUDID = ""
    @State private var selectedVersionID: UUID?
    @State private var selectedCertID: UUID?
    @State private var selectedDeviceID: UUID?
    @State private var removeExisting = false
    @State private var showAdvanced = false
    @State private var options = SigningOptions()
    @State private var importingDylib = false

    private var versions: [AppVersion] { target.versions ?? [] }
    private var versionPlaceholder: String {
        if case .local(let app) = target { return app.version }
        return selectedVersion?.version ?? "1.0"
    }
    private var selectedVersion: AppVersion? {
        versions.first { $0.id == selectedVersionID } ?? versions.first
    }
    /// iOS or tvOS, read from the .ipa (remotely for source apps). Nil while
    /// detecting or when it cannot be told.
    @State private var appPlatform: AppPlatform?
    @State private var isDetectingPlatform = true

    private var connectedDevices: [Device] { model.devices.filter(\.isConnected) }

    /// Connected devices this app can run on. All of them while the platform
    /// is unknown; the install checks again after the download.
    private var compatibleDevices: [Device] {
        connectedDevices.filter { appPlatform?.supports($0.kind) ?? true }
    }

    private var selectedDevice: Device? {
        compatibleDevices.first { $0.id == selectedDeviceID } ?? compatibleDevices.first
    }

    /// The device kind the certificate's profile has to target: the chosen
    /// device's, or the app platform's when no device is connected.
    private var profileKind: Device.Kind? {
        selectedDevice?.kind ?? appPlatform?.profilePlatformKind
    }

    /// Only certificates whose profile targets the right platform can be
    /// picked: an iOS profile can never install on Apple TV and vice versa.
    private var compatibleCertificates: [SigningCertificate] {
        guard let kind = profileKind else { return model.certificates }
        return model.certificates.filter { $0.supports(kind) }
    }

    private var selectedCert: SigningCertificate? {
        let certs = compatibleCertificates
        return certs.first { $0.id == selectedCertID }
            ?? certs.first { $0.id == model.defaultCertificate?.id }
            ?? certs.first
    }

    private var canInstall: Bool {
        !isDetectingPlatform && selectedCert != nil && selectedDevice != nil
            && (target.versions == nil || selectedVersion != nil)
    }

    /// Restores the last-used device when it can run this app.
    private func restoreSelection() {
        if selectedDevice?.id != selectedDeviceID || selectedDeviceID == nil {
            selectedDeviceID = compatibleDevices.first(where: { $0.udid == lastDeviceUDID })?.id
                ?? compatibleDevices.first?.id
        }
    }

    private func detectPlatform() async {
        isDetectingPlatform = true
        switch target {
        case .store(let app, _):
            if let version = selectedVersion {
                appPlatform = await model.platform(of: app, version: version)
            }
        case .local(let app):
            appPlatform = await model.platform(of: app)
        }
        isDetectingPlatform = false
        restoreSelection()
    }

    /// "tvOS" for Apple TV, "iOS" for iPhone and iPad.
    private var profileOSName: String {
        profileKind == .appletv ? "tvOS" : "iOS"
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    header
                }

                if target.versions != nil {
                    Section {
                        Picker("Sürüm", selection: Binding(
                            get: { selectedVersionID ?? versions.first?.id },
                            set: { selectedVersionID = $0 })) {
                            ForEach(versions) { v in
                                Text(verbatim: "\(v.version) · \(formatBytes(v.sizeBytes))").tag(Optional(v.id))
                            }
                        }
                        if let minOS = selectedVersion?.minOSVersion {
                            LabeledContent("En düşük sistem", value: minOS)
                        }
                    }
                }

                Section {
                    LabeledContent("Platform") {
                        if isDetectingPlatform {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Belirleniyor…").foregroundStyle(.secondary)
                            }
                        } else if let appPlatform {
                            Text(verbatim: appPlatform.label)
                        } else {
                            Text("Bilinmiyor").foregroundStyle(.secondary)
                        }
                    }

                    if connectedDevices.isEmpty {
                        LabeledContent("Cihaz") {
                            Text("Bağlı cihaz yok").foregroundStyle(.secondary)
                        }
                    } else if compatibleDevices.isEmpty {
                        LabeledContent("Cihaz") {
                            Text(appPlatform == .tvos ? "Bağlı Apple TV yok" : "Bağlı iPhone veya iPad yok")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("Cihaz", selection: Binding(
                            get: { selectedDevice?.id },
                            set: { selectedDeviceID = $0 })) {
                            ForEach(compatibleDevices) { device in
                                Text(verbatim: device.osVersion.isEmpty
                                     ? device.name
                                     : "\(device.name) · \(device.kind.osName) \(device.osVersion)")
                                    .tag(Optional(device.id))
                            }
                        }
                    }

                    if model.certificates.isEmpty || compatibleCertificates.isEmpty {
                        LabeledContent("Sertifika") {
                            HStack {
                                if !model.certificates.isEmpty {
                                    Text("Uygun sertifika yok").foregroundStyle(.secondary)
                                }
                                Button("Sertifika İçe Aktar…") { router.present(.importCertificate) }
                            }
                        }
                    } else {
                        Picker("Sertifika", selection: Binding(
                            get: { selectedCert?.id },
                            set: { selectedCertID = $0 })) {
                            ForEach(compatibleCertificates) { cert in
                                Text(cert.name).tag(Optional(cert.id))
                            }
                        }
                    }
                } header: {
                    Text("İmzalama ve Hedef")
                } footer: {
                    if let problem = selectionProblem {
                        Label(problem.text, systemImage: problem.symbol)
                            .foregroundStyle(problem.color)
                    }
                }

                Section {
                    Toggle("Önce cihazdaki mevcut sürümü kaldır", isOn: $removeExisting)
                } footer: {
                    Text("Aynı uygulama cihazda farklı bir imzayla kuruluysa kurulum başarısız olur. Bu seçenek önce onu kaldırır; uygulamanın verileri silinir.")
                }

                advancedSection
            }
            .formStyle(.grouped)
            .fitsContent()
            .task(id: selectedVersion?.id) { await detectPlatform() }
            .onChange(of: model.devices) { restoreSelection() }

            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("İmzala ve Kur") { startInstall() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canInstall)
            }
            .padding(20)
        }
        .frame(width: 520)
        .noInitialFocus()
    }

    /// The most important thing to know about the chosen device and
    /// certificate, shown once under the pickers.
    private var selectionProblem: (text: String, symbol: String, color: Color)? {
        if isDetectingPlatform { return nil }
        if !connectedDevices.isEmpty && compatibleDevices.isEmpty, let appPlatform {
            return appPlatform == .tvos
                ? (String(localized: "Bu bir tvOS uygulaması; kurmak için bir Apple TV eşleştirin."),
                   "appletv", .orange)
                : (String(localized: "Bu bir iOS uygulaması; kurmak için bir iPhone veya iPad bağlayın."),
                   "iphone", .orange)
        }
        if !model.certificates.isEmpty && compatibleCertificates.isEmpty {
            return (String(localized: "Bu cihaz için \(profileOSName) profili içeren bir sertifika gerekir."),
                    "exclamationmark.triangle.fill", .orange)
        }
        if let cert = selectedCert {
            if cert.isExpired {
                return (String(localized: "Bu sertifikanın süresi dolmuş; imzalanan uygulama açılmaz."),
                        "xmark.octagon.fill", .red)
            }
            if !cert.hasProvisioningProfile {
                return (String(localized: "Bu sertifikanın provizyon profili yok; cihaza kurulum başarısız olur."),
                        "exclamationmark.triangle.fill", .orange)
            }
            if cert.isExpiringSoon {
                return (String(localized: "Sertifika \(cert.daysUntilExpiration) gün içinde dolacak."),
                        "clock.badge.exclamationmark", .orange)
            }
        }
        if appPlatform == nil, case .store = target {
            return (String(localized: "Platform önceden okunamadı; uyumluluk indirmeden sonra denetlenir."),
                    "info.circle", .secondary)
        }
        if compatibleCertificates.count < model.certificates.count {
            return (String(localized: "Yalnızca \(profileOSName) profili olan sertifikalar listeleniyor."),
                    "line.3.horizontal.decrease.circle", .secondary)
        }
        return nil
    }

    @ViewBuilder private var advancedSection: some View {
        Section {
            DisclosureGroup("Gelişmiş Seçenekler", isExpanded: $showAdvanced) {
                TextField("Uygulama adı", text: $options.displayName, prompt: Text(target.name))
                TextField("Bundle identifier", text: $options.bundleIdentifier,
                          prompt: Text(target.bundleIdentifier))
                TextField("Sürüm", text: $options.bundleVersion, prompt: Text(verbatim: versionPlaceholder))

                ForEach(options.injectDylibs, id: \.self) { url in
                    HStack {
                        Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(.secondary)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            options.injectDylibs.removeAll { $0 == url }
                        } label: {
                            Label("Kaldır", systemImage: "minus.circle")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .help("Bu dylib'i listeden çıkar")
                    }
                }
                Button("Dylib Ekle…", systemImage: "plus") { importingDylib = true }
                    .help("Uygulamaya yüklenecek .dylib dosyaları ekler (tweak/eklenti). Dosyalar uygulama paketine kopyalanır ve yürütülebilir dosyaya bağlanır.")
                Toggle("Zayıf bağla (weak inject)", isOn: $options.weakInject)
                    .help("Dylib'i LC_LOAD_WEAK_DYLIB olarak bağlar: dosya cihazda bulunamazsa uygulama çökmez, yüklemeyi atlar. Emin değilseniz kapalı bırakın.")
            }
        } footer: {
            // Only while open, so the closed sheet stays short.
            if showAdvanced {
                Text("Boş alanlar uygulamanın özgün değerini korur. Profilin App ID'si wildcard değilse (ör. com.adiniz.uygulama), bundle identifier'ı bu ID ile aynı yapın; aksi halde kurulum reddedilir.")
            }
        }
        .fileImporter(isPresented: $importingDylib,
                      allowedContentTypes: [.dylibType], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { options.injectDylibs.append(contentsOf: urls) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            RemoteIcon(url: target.iconURL, symbol: target.iconSymbol, tintHex: target.tintHex, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.name).font(.headline)
                Text(target.developerName).foregroundStyle(.secondary)
                Text(target.bundleIdentifier).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func startInstall() {
        guard let cert = selectedCert, let device = selectedDevice else { return }
        lastDeviceUDID = device.udid  // remember for next time
        switch target {
        case .store(let app, let sourceName):
            if let v = selectedVersion {
                model.signAndInstall(app, version: v, certificate: cert, device: device,
                                     sourceName: sourceName, removeExisting: removeExisting,
                                     options: options)
            }
        case .local(let app):
            model.installLibraryApp(app, certificate: cert, device: device,
                                    removeExisting: removeExisting, options: options)
        }
        dismiss()
    }
}
