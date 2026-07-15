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
    private var selectedVersion: AppVersion? {
        versions.first { $0.id == selectedVersionID } ?? versions.first
    }
    private var selectedCert: SigningCertificate? {
        model.certificates.first { $0.id == selectedCertID } ?? model.defaultCertificate
    }
    private var connectedDevices: [Device] { model.devices.filter(\.isConnected) }
    private var selectedDevice: Device? {
        model.devices.first { $0.id == selectedDeviceID } ?? connectedDevices.first
    }

    private var canInstall: Bool {
        selectedCert != nil && selectedDevice != nil
            && (target.versions == nil || selectedVersion != nil)
    }

    /// Restores the last-used device and picks a certificate matching it.
    private func restoreSelection() {
        if selectedDeviceID == nil {
            selectedDeviceID = connectedDevices.first(where: { $0.udid == lastDeviceUDID })?.id
                ?? connectedDevices.first?.id
        }
        if let device = selectedDevice { autoSelectCertificate(for: device) }
    }

    /// Chooses a certificate whose provisioning profile matches the device's
    /// platform (tvOS profile for Apple TV, iOS profile for iPhone/iPad).
    private func autoSelectCertificate(for device: Device) {
        if let current = model.certificates.first(where: { $0.id == selectedCertID }),
           current.supports(device.kind) { return }
        if let def = model.defaultCertificate, def.supports(device.kind) {
            selectedCertID = def.id
        } else if let match = model.certificates.first(where: { $0.supports(device.kind) }) {
            selectedCertID = match.id
        } else {
            selectedCertID = model.defaultCertificate?.id
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Form {
                if target.versions != nil {
                    Section("Sürüm") {
                        Picker("Sürüm", selection: Binding(
                            get: { selectedVersionID ?? versions.first?.id },
                            set: { selectedVersionID = $0 })) {
                            ForEach(versions) { v in
                                Text("v\(v.version) · \(formatBytes(v.sizeBytes))").tag(Optional(v.id))
                            }
                        }
                        if let d = selectedVersion?.localizedDescription, !d.isEmpty {
                            Text(d).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                Section("İmzalama Sertifikası") {
                    if model.certificates.isEmpty {
                        Label("Önce bir sertifika içe aktar.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else {
                        Picker("Sertifika", selection: Binding(
                            get: { selectedCertID ?? model.defaultCertificate?.id },
                            set: { selectedCertID = $0 })) {
                            ForEach(model.certificates) { cert in
                                Text(cert.name).tag(Optional(cert.id))
                            }
                        }
                        if let cert = selectedCert {
                            if cert.isExpired {
                                Label("Süresi dolmuş", systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.caption)
                            } else if cert.isExpiringSoon {
                                Label("\(cert.daysUntilExpiration) gün içinde dolacak", systemImage: "clock.badge.exclamationmark")
                                    .foregroundStyle(.orange).font(.caption)
                            }
                        }
                    }
                }

                Section("Hedef Cihaz") {
                    if connectedDevices.isEmpty {
                        Label("Bağlı cihaz yok.", systemImage: "cable.connector.slash")
                            .foregroundStyle(.orange)
                    } else {
                        Picker("Cihaz", selection: Binding(
                            get: { selectedDeviceID ?? connectedDevices.first?.id },
                            set: { selectedDeviceID = $0 })) {
                            ForEach(connectedDevices) { device in
                                Text("\(device.name) · \(device.kind.osName) \(device.osVersion)")
                                    .tag(Optional(device.id))
                            }
                        }
                        if let device = selectedDevice, let cert = selectedCert, !cert.supports(device.kind) {
                            Label("Seçili sertifika bu cihazın platformuyla eşleşmiyor olabilir.",
                                  systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange).font(.caption)
                        }
                    }
                }

                Section {
                    Toggle("Kurulumdan önce mevcut sürümü kaldır", isOn: $removeExisting)
                } footer: {
                    Text("Cihazda farklı bir imzayla kurulmuş aynı uygulama varsa, kimlik uyuşmazlığı hatasını önler. Uygulamanın verileri silinir.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                advancedSection
            }
            .formStyle(.grouped)
            .onAppear { restoreSelection() }
            .onChange(of: selectedDeviceID) {
                if let device = selectedDevice { autoSelectCertificate(for: device) }
            }

            Divider()
            HStack {
                Spacer()
                Button("İptal") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("İmzala & Kur") { startInstall() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canInstall)
            }
            .padding(20)
        }
        .frame(width: 500, height: 560)
    }

    @ViewBuilder private var advancedSection: some View {
        Section {
            DisclosureGroup("Gelişmiş Seçenekler", isExpanded: $showAdvanced) {
                TextField("Uygulama adı", text: $options.displayName, prompt: Text(target.name))
                TextField("Bundle identifier", text: $options.bundleIdentifier,
                          prompt: Text(target.bundleIdentifier))
                TextField("Sürüm", text: $options.bundleVersion, prompt: Text(verbatim: "1.0"))

                ForEach(options.injectDylibs, id: \.self) { url in
                    HStack {
                        Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(.secondary)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            options.injectDylibs.removeAll { $0 == url }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Dylib Ekle…", systemImage: "plus") { importingDylib = true }
                    .help("Uygulamaya yüklenecek .dylib dosyaları ekle (tweak/eklenti). Dosyalar uygulama paketine kopyalanır ve yürütülebilir dosyaya bağlanır.")
                HStack(spacing: 6) {
                    Toggle("Zayıf bağla (weak inject)", isOn: $options.weakInject)
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(.secondary)
                        .help("Dylib'i LC_LOAD_WEAK_DYLIB olarak bağlar: dosya cihazda bulunamazsa uygulama çökmez, yüklemeyi atlar. Emin değilsen kapalı bırak.")
                }
            }
        } footer: {
            Text("Boş alanlar uygulamanın özgün değerini korur. Bu seçenekler ileri düzey kullanıcılar içindir; yanlış bir bundle identifier profil eşleşmesini bozabilir.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .fileImporter(isPresented: $importingDylib,
                      allowedContentTypes: [.dylibType], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { options.injectDylibs.append(contentsOf: urls) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            RemoteIcon(url: target.iconURL, symbol: target.iconSymbol, tintHex: target.tintHex, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.name).font(.title3).fontWeight(.semibold)
                Text(target.developerName).font(.callout).foregroundStyle(.secondary)
                Text(target.bundleIdentifier).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(20)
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
