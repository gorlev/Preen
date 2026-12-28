// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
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

/// Configure and start a job: version (source apps), how to sign, where the
/// result goes (a device or a file), and the target device and certificate.
struct InstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    let target: InstallTarget
    @AppStorage("preen.lastDeviceUDID") private var lastDeviceUDID = ""
    @State private var selectedVersionID: UUID?
    @State private var selectedCertID: UUID?
    @State private var selectedDeviceID: UUID?
    @State private var mode: SigningMode = .certificate
    @State private var destination: SigningDestination = .device
    @State private var removeExisting = false
    @State private var keepsData = true
    @State private var openWithJIT = false
    @State private var options = SigningOptions()
    /// The options taken from the last install, while the user has not
    /// changed them.
    @State private var savedOptions = SigningOptions()
    /// Tweaks picked before this sheet opened. They join the saved options.
    @State private var addedTweaks: [URL] = []
    /// Further devices to install on, by UDID.
    @State private var extraDevices: Set<String> = []
    @State private var showAdvanced = false
    @State private var showAppleSignIn = false
    @State private var didChooseDefaultMode = false

    /// iOS or tvOS, read from the .ipa (remotely for source apps). Nil while
    /// detecting or when it cannot be told.
    @State private var appPlatform: AppPlatform?
    @State private var isDetectingPlatform = true
    /// The local .ipa has the App Store's encryption: it can only be installed
    /// with the signature it has.
    @State private var isEncrypted = false

    private var versions: [AppVersion] { target.versions ?? [] }
    private var selectedVersion: AppVersion? {
        versions.first { $0.id == selectedVersionID } ?? defaultVersion
    }

    /// The newest version the chosen device can run.
    private var defaultVersion: AppVersion? {
        guard let device = selectedDevice else { return versions.first }
        return versions.first { device.canRun(minimumOSVersion: $0.minOSVersion) } ?? versions.first
    }

    private var minimumOSVersion: String? {
        if case .local(let app) = target { return app.minOSVersion }
        return selectedVersion?.minOSVersion
    }

    /// Why this version cannot run on `device`, if it cannot.
    private func systemProblem(on device: Device?) -> String? {
        guard let device, let minimum = minimumOSVersion,
              mode == .keepSignature || !options.supportOlderOS,
              !device.canRun(minimumOSVersion: minimum) else { return nil }
        return AppModel.systemProblem(minimum: minimum, device: device)
    }

    private var otherDevices: [Device] {
        guard let selected = selectedDevice else { return [] }
        // The certificate and the app fit one platform, even while the app's
        // own platform is still unknown.
        return compatibleDevices.filter {
            $0.id != selected.id && ($0.kind == .appletv) == (selected.kind == .appletv)
        }
    }

    private var chosenExtraDevices: [Device] {
        guard selectedDevice != nil else { return [] }
        return otherDevices.filter { extraDevices.contains($0.udid) && systemProblem(on: $0) == nil }
    }

    /// Starts with the options of the last install, so an update keeps its
    /// tweaks, name and icon. Never replaces what the user has changed.
    private func applySavedOptions() {
        guard options == savedOptions.addingTweaks(addedTweaks) else { return }
        let record = selectedDevice.flatMap { model.lastInstall(of: target.bundleIdentifier, on: $0.udid) }
            ?? model.lastInstall(of: target.bundleIdentifier, on: nil)
        savedOptions = InstallHistory.options(from: record, installing: versionPlaceholder)
        options = savedOptions.addingTweaks(addedTweaks)
    }

    private var connectedDevices: [Device] { model.devices.filter(\.isConnected) }

    /// Connected devices this app can run on. All of them while the platform
    /// is unknown; the install checks again after the download.
    private var compatibleDevices: [Device] {
        connectedDevices.filter { appPlatform?.supports($0.kind) ?? true }
    }

    private var selectedDevice: Device? {
        guard destination == .device else { return nil }
        return compatibleDevices.first { $0.id == selectedDeviceID } ?? compatibleDevices.first
    }

    /// The device kind the certificate's profile has to target: the chosen
    /// device's, or the app platform's otherwise.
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
        guard mode == .certificate else { return nil }
        let certs = compatibleCertificates
        return certs.first { $0.id == selectedCertID }
            ?? certs.first { $0.id == model.defaultCertificate?.id }
            ?? certs.first
    }

    private var canStart: Bool {
        guard !isDetectingPlatform, target.versions == nil || selectedVersion != nil else { return false }
        if isEncrypted && mode != .keepSignature { return false }
        if mode == .certificate && selectedCert == nil { return false }
        if mode == .appleID && !model.isSignedInWithAppleID { return false }
        if destination == .device && (selectedDevice == nil || systemProblem(on: selectedDevice) != nil) { return false }
        return true
    }

    private var startTitle: LocalizedStringKey {
        switch (mode, destination) {
        case (.keepSignature, _): return "Kur"
        case (_, .file): return "İmzala ve Kaydet…"
        case (_, .device): return "İmzala ve Kur"
        }
    }

    /// The newest install of this app on `device` by Preen, whatever it was
    /// signed with. Apple ID installs carry the team id after the original
    /// identifier, so those count too.
    private func existingInstall(on device: Device?) -> InstallRecord? {
        guard let device else { return nil }
        return model.lastInstall(of: target.bundleIdentifier, on: device.udid)
    }

    /// The bundle id this install will give the app on the device. iOS treats
    /// a different id as a different app, so it decides between replacing the
    /// installed copy and adding a second one.
    private var plannedBundleIdentifier: String {
        if mode == .keepSignature { return target.bundleIdentifier }
        let base = options.bundleIdentifier.isEmpty ? target.bundleIdentifier : options.bundleIdentifier
        if mode == .appleID, let team = model.appleTeam?.id, !base.hasSuffix(".\(team)") {
            return "\(base).\(team)"
        }
        return base
    }

    /// Whether this install signs with another identity than `record` did.
    /// The bundle id can match while the profile's application-identifier
    /// differs, and iOS then refuses the upgrade.
    private func signsDifferently(from record: InstallRecord) -> Bool {
        guard mode != .keepSignature else { return false }
        if record.mode != mode { return true }
        return mode == .certificate && record.certificateID != selectedCert?.id
    }

    /// Whether the method of `record` can still be chosen (its certificate
    /// may have been removed since).
    private func canUseMethod(of record: InstallRecord) -> Bool {
        guard record.mode == .certificate else { return true }
        return record.certificateID.map { id in model.certificates.contains { $0.id == id } } ?? false
    }

    /// Picks the signing method (and certificate) the app was installed with
    /// on this device before, so installing again replaces that copy.
    private func useMethod(of record: InstallRecord) {
        mode = record.mode
        if record.mode == .certificate, let id = record.certificateID,
           model.certificates.contains(where: { $0.id == id }) {
            selectedCertID = id
        }
    }

    /// JIT needs a development signature: an Apple ID always gives one, a
    /// certificate only with a development profile.
    private var signatureAllowsJIT: Bool {
        switch mode {
        case .appleID: return true
        case .certificate: return selectedCert?.platform == .development
        case .adhoc, .keepSignature: return false
        }
    }

    /// Packages from a repository are named `package_version_architecture.deb`.
    private var injectionNames: String {
        options.injections.map { url in
            let name = url.deletingPathExtension().lastPathComponent
            return url.pathExtension == "deb" ? String(name.prefix { $0 != "_" }) : name
        }.joined(separator: ", ")
    }

    /// Why the JIT switch is off limits, or what it is for.
    private var jitNote: String {
        if !signatureAllowsJIT {
            return mode == .adhoc
                ? String(localized: "Ad-hoc imzalı uygulamalar JIT ile açılamaz.")
                : String(localized: "JIT için geliştirme profili olan bir sertifika gerekir; bu sertifikanın profili dağıtım veya Ad Hoc profili.")
        }
        if openWithJIT {
            return String(localized: "JIT yalnızca bu açılış için geçerlidir. Sonraki açılışlarda uygulamayı Kütüphane'den veya Cihazlar'dan JIT ile açın.")
        }
        return String(localized: "Emülatör ve sanal makine gibi uygulamaların hızlı çalışması için.")
    }

    /// Restores the last-used device when it can run this app.
    private func restoreSelection() {
        if selectedDeviceID == nil || !compatibleDevices.contains(where: { $0.id == selectedDeviceID }) {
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
            if let url = app.localIPAURL { isEncrypted = await model.isEncrypted(url) }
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
                Section { header }

                if target.versions != nil {
                    Section {
                        Picker("Sürüm", selection: Binding(
                            get: { selectedVersion?.id },
                            set: { selectedVersionID = $0 })) {
                            ForEach(versions) { v in
                                Text(verbatim: versionTitle(v)).tag(Optional(v.id))
                            }
                        }
                        if let minOS = selectedVersion?.minOSVersion {
                            LabeledContent("En düşük sistem", value: minOS)
                        }
                    }
                }

                signingSection
                targetSection
                otherDevicesSection

                if destination == .device, let record = existingInstall(on: selectedDevice),
                   record.bundleIdentifier != plannedBundleIdentifier {
                    Section {
                        Label {
                            Text("\(target.name) bu cihazda başka bir imzayla kurulu (\(record.bundleIdentifier)). Bu seçenekle ikinci bir kopya olarak kurulur.")
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "square.on.square").foregroundStyle(.orange)
                        }
                        if record.mode != .keepSignature {
                            LabeledContent("Mevcut kopyayı güncellemek için") {
                                Button("Önceki Yöntemi Kullan") { useMethod(of: record) }
                            }
                        }
                    }
                }

                if destination == .device, let record = existingInstall(on: selectedDevice),
                   record.bundleIdentifier == plannedBundleIdentifier, signsDifferently(from: record),
                   !removeExisting {
                    Section {
                        Label {
                            Text("\(target.name) bu cihazda başka bir sertifikayla kurulu (\(record.certificateName ?? (record.mode == .appleID ? "Apple ID" : record.bundleIdentifier))). iOS bu kopyanın üzerine farklı bir imzayla kurmaya izin vermez.")
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        if record.mode != .keepSignature, canUseMethod(of: record) {
                            LabeledContent("Mevcut kopyayı güncellemek için") {
                                Button("Önceki Yöntemi Kullan") { useMethod(of: record) }
                            }
                        }
                        LabeledContent("Ya da yeniden kurarak") {
                            Button("Önce Mevcut Sürümü Kaldır") { removeExisting = true }
                        }
                    }
                }

                if destination == .device && mode != .keepSignature {
                    Section {
                        Toggle(isOn: $removeExisting) {
                            Text("Önce cihazdaki mevcut sürümü kaldır")
                            Text("Farklı bir imzayla kurulu kopyayı ve verilerini önce siler; aksi halde kurulum başarısız olur.")
                            if let device = selectedDevice, !chosenExtraDevices.isEmpty {
                                Text("Yalnızca \(device.name) için geçerlidir.")
                            }
                        }
                        if removeExisting {
                            // iOS lets data be written back only to an app
                            // signed for development, as with JIT.
                            Toggle(isOn: Binding(
                                get: { keepsData && signatureAllowsJIT }, set: { keepsData = $0 })) {
                                Text("Uygulama verilerini koru")
                                Text(!signatureAllowsJIT
                                     ? "Bunun için Apple ID veya geliştirme profili olan bir sertifika gerekir. Bu imzayla veriler silinir."
                                     : "Dosyalar ve ayarlar önce Mac'e yedeklenir, kurulumdan sonra geri konur. Yedek alınamazsa hiçbir şey silinmez. Anahtar Zinciri'ndeki oturumlar taşınmaz.")
                            }
                            .disabled(!signatureAllowsJIT)
                        }
                        Toggle(isOn: Binding(
                            get: { openWithJIT && signatureAllowsJIT }, set: { openWithJIT = $0 })) {
                            Text("Kurduktan sonra JIT ile aç")
                            Text(jitNote)
                        }
                        .disabled(!signatureAllowsJIT)
                    }
                }

                if !options.injections.isEmpty {
                    Section {
                        LabeledContent("Eklenecek tweak'ler", value: injectionNames)
                        if mode == .keepSignature {
                            Label("Mevcut imza korunurken tweak eklenemez. Başka bir imzalama yöntemi seçin.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if mode != .keepSignature {
                    Section {
                        LabeledContent("Gelişmiş Seçenekler") {
                            HStack {
                                if options.changeCount > 0 {
                                    Text("\(options.changeCount) değişiklik").foregroundStyle(.secondary)
                                }
                                Button("Düzenle…") { showAdvanced = true }
                            }
                        }
                    } footer: {
                        if options.changeCount > 0 && options == savedOptions {
                            Label("Son kurulumdaki seçenekler kullanılıyor.", systemImage: "clock.arrow.circlepath")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            // Grows with its content up to a height that fits a small window,
            // then scrolls.
            .frame(minHeight: 380, idealHeight: 600, maxHeight: 600)
            .task(id: selectedVersion?.id) { await detectPlatform() }
            .onAppear { if SnapshotMode.page == "installAdvanced" { showAdvanced = true } }
            .onChange(of: model.devices) { restoreSelection() }
            .onChange(of: selectedDevice?.udid) { applySavedOptions() }
            .onChange(of: selectedVersion?.id) { applySavedOptions() }
            .onChange(of: mode) { _, new in
                if new == .keepSignature || new == .appleID { destination = .device }
            }
            .onAppear {
                // Apple ID first when signed in, or when nothing is set up yet
                // (the sheet then offers to sign in).
                guard !didChooseDefaultMode else { return }
                didChooseDefaultMode = true
                addedTweaks = router.pendingInjections
                options = savedOptions.addingTweaks(addedTweaks)
                router.pendingInjections = []
                openWithJIT = model.opensWithJIT(target.bundleIdentifier)
                let device = compatibleDevices.first(where: { $0.udid == lastDeviceUDID }) ?? selectedDevice
                if let preferred = router.preferredSigningMode {
                    mode = preferred
                    router.preferredSigningMode = nil
                } else if let record = existingInstall(on: device), record.mode != .keepSignature {
                    // Installing again should replace the copy on the device,
                    // not add a second one under another identifier.
                    useMethod(of: record)
                } else if model.isSignedInWithAppleID || model.certificates.isEmpty {
                    mode = .appleID
                }
                applySavedOptions()
            }

            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(startTitle) { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
            .padding(20)
        }
        .frame(width: 540)
        .noInitialFocus()
        .sheet(isPresented: $showAppleSignIn) { AppleSignInSheet() }
        .sheet(isPresented: $showAdvanced) {
            AdvancedSigningOptionsSheet(options: $options, target: target,
                                        versionPlaceholder: versionPlaceholder,
                                        appPlatform: appPlatform)
        }
    }

    private var versionPlaceholder: String {
        if case .local(let app) = target { return app.version }
        return selectedVersion?.version ?? "1.0"
    }

    // MARK: Sections

    @ViewBuilder private var signingSection: some View {
        Section {
            Picker("İmza", selection: $mode) {
                Text("Apple ID ile imzala").tag(SigningMode.appleID)
                Text("Sertifikayla imzala").tag(SigningMode.certificate)
                Text("Ad-hoc imzala").tag(SigningMode.adhoc)
                Text("Mevcut imzayı koru").tag(SigningMode.keepSignature)
            }

            if mode == .appleID {
                if let email = model.appleEmail {
                    LabeledContent("Apple ID", value: email)
                } else {
                    LabeledContent("Apple ID") {
                        Button("Giriş Yap…") { showAppleSignIn = true }
                    }
                }
            }

            if mode == .certificate {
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
            }
        } header: {
            Text("İmzalama")
        } footer: {
            if let note = signingNote {
                Label(note.text, systemImage: note.symbol)
                    .foregroundStyle(note.color)
            }
        }
    }

    @ViewBuilder private var targetSection: some View {
        Section {
            Picker("Hedef", selection: $destination) {
                Text("Cihaza kur").tag(SigningDestination.device)
                Text("IPA olarak kaydet").tag(SigningDestination.file)
            }
            .pickerStyle(.segmented)
            .disabled(mode == .keepSignature || mode == .appleID)

            LabeledContent("Platform") {
                if isDetectingPlatform {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Belirleniyor…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                } else if let appPlatform {
                    Text(verbatim: appPlatform.label)
                } else {
                    Text("Bilinmiyor").foregroundStyle(.secondary)
                }
            }

            if destination == .device {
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
            }
        } footer: {
            if let note = targetNote {
                Label(note.text, systemImage: note.symbol)
                    .foregroundStyle(note.color)
            }
        }
    }

    private func versionTitle(_ version: AppVersion) -> String {
        let title = "\(version.version) · \(formatBytes(version.sizeBytes))"
        guard let minimum = version.minOSVersion, let device = selectedDevice,
              !device.canRun(minimumOSVersion: minimum) else { return title }
        return "\(title) · \(device.kind.osName) \(minimum)+"
    }

    /// The other connected devices the app fits, each with its own job.
    @ViewBuilder private var otherDevicesSection: some View {
        if selectedDevice != nil && !otherDevices.isEmpty {
            Section("Bu cihazlara da kur") {
                ForEach(otherDevices) { device in
                    let problem = systemProblem(on: device)
                    Toggle(isOn: Binding(
                        get: { problem == nil && extraDevices.contains(device.udid) },
                        set: { if $0 { extraDevices.insert(device.udid) } else { extraDevices.remove(device.udid) } })) {
                        Text(verbatim: device.osVersion.isEmpty
                             ? device.name : "\(device.name) · \(device.kind.osName) \(device.osVersion)")
                        if let problem {
                            Text(problem)
                        } else if let record = existingInstall(on: device), signsDifferently(from: record) {
                            Text("Burada başka bir imzayla kurulu; üzerine kurulamayabilir.")
                        }
                    }
                    .disabled(problem != nil)
                }
            }
        }
    }

    private typealias Note = (text: String, symbol: String, color: Color)

    /// The most important thing to know about the chosen signing.
    private var signingNote: Note? {
        if isEncrypted && mode != .keepSignature {
            return (IPAError.encrypted.localizedDescription, "lock.fill", .orange)
        }
        switch mode {
        case .appleID:
            guard model.isSignedInWithAppleID else {
                return (String(localized: "Developer hesabı gerekmez: ücretsiz bir Apple ID yeterlidir. Preen sertifikayı ve profili sizin için oluşturur."),
                        "info.circle", .secondary)
            }
            if model.appleTeam?.isFree ?? true {
                return (String(localized: "Ücretsiz hesapla imza 7 gün geçerlidir; Preen süresi dolmadan yeniler. Bundle ID'nin sonuna takım kimliği eklenir."),
                        "info.circle", .secondary)
            }
            return nil
        case .adhoc:
            return (String(localized: "Ad-hoc imzalı uygulamalar yalnızca imza denetimini atlayan cihazlarda (jailbreak, TrollStore) çalışır."),
                    "info.circle", .secondary)
        case .keepSignature:
            return (String(localized: "Uygulama olduğu gibi kurulur; bu cihaz için zaten imzalanmış olmalıdır."),
                    "info.circle", .secondary)
        case .certificate:
            break
        }
        if isDetectingPlatform || mode != .certificate { return nil }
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
        if compatibleCertificates.count < model.certificates.count {
            return (String(localized: "Yalnızca \(profileOSName) profili olan sertifikalar listeleniyor."),
                    "line.3.horizontal.decrease.circle", .secondary)
        }
        return nil
    }

    /// The most important thing to know about the target.
    private var targetNote: Note? {
        if isDetectingPlatform || destination == .file { return nil }
        if !connectedDevices.isEmpty && compatibleDevices.isEmpty, let appPlatform {
            return appPlatform == .tvos
                ? (String(localized: "Bu bir tvOS uygulaması; kurmak için bir Apple TV eşleştirin."),
                   "appletv", .orange)
                : (String(localized: "Bu bir iOS uygulaması; kurmak için bir iPhone veya iPad bağlayın."),
                   "iphone", .orange)
        }
        if let problem = systemProblem(on: selectedDevice) {
            return (problem, "exclamationmark.triangle.fill", .orange)
        }
        if appPlatform == nil, case .store = target {
            return (String(localized: "Platform önceden okunamadı; uyumluluk indirmeden sonra denetlenir."),
                    "info.circle", .secondary)
        }
        return nil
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
        .accessibilityElement(children: .combine)
    }

    // MARK: Start

    private func start() {
        var request = InstallRequest(mode: mode, destination: destination,
                                     certificate: selectedCert, device: selectedDevice,
                                     removeExisting: removeExisting, keepsData: removeExisting && keepsData && signatureAllowsJIT,
                                     options: mode == .keepSignature ? .none : options)
        if destination == .device && signatureAllowsJIT {
            request.openWithJIT = openWithJIT
            model.setOpensWithJIT(openWithJIT, for: target.bundleIdentifier)
        }
        if destination == .file {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.ipaType]
            panel.canCreateDirectories = true
            let base = options.displayName.isEmpty ? target.name : options.displayName
            panel.nameFieldStringValue = "\(base)\(mode == .adhoc ? "-adhoc" : "")-signed.ipa"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            request.exportURL = url
        }
        if let device = request.device { lastDeviceUDID = device.udid }
        // Removing the old copy and JIT were chosen for the first device only.
        let requests = [request] + chosenExtraDevices.map { device in
            var other = request
            other.device = device
            other.removeExisting = false
            other.openWithJIT = false
            return other
        }
        switch target {
        case .store(let app, let sourceName):
            guard let version = selectedVersion else { return }
            for request in requests {
                model.signAndInstall(app, version: version, request: request, sourceName: sourceName)
            }
        case .local(let app):
            for request in requests { model.installLibraryApp(app, request: request) }
        }
        dismiss()
    }
}
