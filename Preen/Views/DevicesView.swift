// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct DeviceList: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router

        Group {
            if model.devices.isEmpty {
                ContentUnavailableView {
                    Label(model.isScanningDevices ? "Cihazlar aranıyor…" : "Cihaz yok",
                          systemImage: "iphone.gen3")
                } description: {
                    Text("Bir iPhone veya iPad'i kabloyla ya da Wi-Fi üzerinden bağlayın veya bir Apple TV'yi kablosuz eşleştirin.")
                } actions: {
                    Button("Cihaz Ekle…") { router.present(.addDevice) }
                }
            } else {
                List(model.devices, id: \.udid, selection: $router.deviceSelection) { device in
                    DeviceRow(device: device)
                        .tag(device.udid)
                        .contextMenu {
                            Button("UDID'yi Kopyala") { copyToPasteboard(device.udid) }
                        }
                }
            }
        }
        .navigationTitle("Cihazlar")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Yeniden Tara", systemImage: "arrow.clockwise") {
                    Task { await model.refreshDevices() }
                }
                .disabled(model.isScanningDevices)
                .help("Bağlı cihazları yeniden tara (⌘R)")
                Button("Cihaz Ekle…", systemImage: "plus") { router.present(.addDevice) }
                    .help("iPhone, iPad veya Apple TV bağla (⇧⌘N)")
            }
        }
        .task {
            // Live-refresh while the Devices page is visible so plugging in or
            // unplugging a device is reflected without a manual rescan.
            await model.watchDevices()
        }
    }
}

struct DeviceRow: View {
    @Environment(AppModel.self) private var model
    let device: Device

    var body: some View {
        HStack(spacing: 10) {
            // The subtitle already names the system (iOS, iPadOS, tvOS).
            Image(systemName: device.kind.symbol)
                .font(.title2)
                .foregroundStyle(device.isConnected ? Color.primary : Color.secondary)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).lineLimit(1)
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if model.phonesToUpdate.contains(device.udid) {
                    Label("Preen güncellenebilir", systemImage: "arrow.down.circle.fill")
                        .font(.subheadline)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: device.connection.symbol)
                .foregroundStyle(.secondary)
                .help(device.connection.label)
                .accessibilityLabel(device.connection.label)
        }
        .padding(.vertical, 3)
        .opacity(device.isConnected ? 1 : 0.6)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        let os = device.osVersion.isEmpty ? device.kind.label : "\(device.kind.osName) \(device.osVersion)"
        return device.isConnected ? os : "\(os) · \(String(localized: "Çevrimdışı"))"
    }
}

struct DeviceDetailContainer: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    var body: some View {
        if let device = model.devices.first(where: { $0.udid == router.deviceSelection }) {
            DeviceDetail(device: device)
        } else {
            NoSelectionView(title: "Bir cihaz seçin", systemImage: "iphone.gen3")
        }
    }
}

struct DeviceDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.openWindow) private var openWindow
    let device: Device
    @State private var wifiMessage: String?
    @State private var isEnablingWifi = false

    var body: some View {
        Form {
            Section {
                DetailHeader(title: device.name, subtitle: device.kind.label) {
                    Image(systemName: device.kind.symbol)
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                } actions: {
                    Label(device.isConnected ? "Bağlı" : "Çevrimdışı",
                          systemImage: device.isConnected ? "checkmark.circle.fill" : "minus.circle")
                        .foregroundStyle(device.isConnected ? Color.green : Color.secondary)
                }
            }

            Section("Bilgiler") {
                if !device.osVersion.isEmpty {
                    LabeledContent("Sistem", value: "\(device.kind.osName) \(device.osVersion)")
                }
                LabeledContent("UDID") { CopyableValue(value: device.udid) }
                LabeledContent("Bağlantı") {
                    Label(device.connection.label, systemImage: device.connection.symbol)
                }
                LabeledContent("Eşleşme") {
                    Label(device.isPaired ? "Eşleştirildi" : "Eşleştirilmedi",
                          systemImage: device.isPaired ? "link" : "link.badge.plus")
                        .foregroundStyle(device.isPaired ? Color.primary : Color.orange)
                }
            }

            if !device.isPaired && device.connection == .wireless {
                Section {
                    LabeledContent("Kablosuz eşleştirme") {
                        Button("Eşleştir…") { router.present(.addDevice) }
                    }
                } footer: {
                    Text("Bu cihaz Wi-Fi'de görünüyor, ama uygulama kurmak ve listelemek için önce Preen ile eşleştirilmesi gerekiyor.")
                }
            }

            if model.offersPhoneClient(on: device) {
                PhoneClientSection(device: device)
            }

            if device.isConnected && device.isPaired {
                DeviceAppsSection(device: device)

                Section {
                    LabeledContent("Cihaz günlüğü") {
                        Button("Günlüğü Göster") {
                            UserDefaults.standard.set(device.udid, forKey: DeviceLogWindow.deviceKey)
                            openWindow(id: DeviceLogWindow.id)
                        }
                    }
                } footer: {
                    Text("Uygulama açılmıyor ya da çöküyorsa nedeni çoğu zaman cihazın günlüğünde yazar.")
                }
            }

            if device.connection == .usb && device.kind != .appletv {
                Section {
                    HStack {
                        Button("Wi-Fi Bağlantısını Etkinleştir") { enableWifi() }
                            .disabled(isEnablingWifi)
                        if isEnablingWifi {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel(Text("Wi-Fi bağlantısı etkinleştiriliyor…"))
                        }
                    }
                } header: {
                    Text("Kablosuz")
                } footer: {
                    Text("Etkinleştirdikten sonra cihaz, kablo çıkarılsa da Mac ile aynı Wi-Fi ağındayken listede kalır.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(device.name)
        .alert("Wi-Fi", isPresented: Binding(
            get: { wifiMessage != nil }, set: { if !$0 { wifiMessage = nil } })) {
            Button("Tamam", role: .cancel) {}
        } message: { Text(wifiMessage ?? "") }
    }

    private func enableWifi() {
        isEnablingWifi = true
        Task {
            defer { isEnablingWifi = false }
            do {
                try await model.enableWifi(device)
                wifiMessage = String(localized: "\(device.name) için Wi-Fi bağlantısı etkinleştirildi. USB kablosunu çıkardıktan sonra aynı ağda görünmeye devam eder.")
            } catch {
                wifiMessage = describe(error)
            }
        }
    }
}

/// Connects a new device. iPhone and iPad only need a cable and a trust prompt;
/// Apple TV goes through native RemotePairing with an on-screen PIN.
struct AddDeviceSheet: View {
    private enum Kind: Hashable { case phone, appleTV }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Kind = .phone
    @State private var appleTVs: [AppleTVPairingCandidate] = []
    @State private var selectedAppleTVID = ""
    @State private var pairingCode = ""
    @State private var isDiscoveringAppleTVs = false
    @State private var isPairingAppleTV = false
    @State private var appleTVPairingState = "idle"
    @State private var appleTVMessage: String?
    @State private var appleTVPairingSucceeded = false
    @State private var pairingTask: Task<Void, Never>?
    @State private var phonePairingState = "idle"
    @State private var phonePairingCode: String?
    @State private var phoneMessage: String?
    @State private var phonePairingSucceeded = false
    @FocusState private var pinFocused: Bool

    private var selectedAppleTV: AppleTVPairingCandidate? {
        appleTVs.first { $0.id == selectedAppleTVID }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Centered above the steps, like a tab switch: it changes the
            // whole page rather than one setting.
            Picker("Cihaz türü", selection: $kind) {
                Text("iPhone veya iPad").tag(Kind.phone)
                Text("Apple TV").tag(Kind.appleTV)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity)
            .padding(.top, 20)

            Form {
                switch kind {
                case .phone: phoneSections
                case .appleTV: appleTVSections
                }
            }
            .formStyle(.grouped)
            .fitsContent()

            HStack {
                if model.isScanningDevices {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text("Cihazlar aranıyor…"))
                }
                Spacer()
                Button("Bitti") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 520)
        .noInitialFocus()
        .dismissesOnEscape { dismiss() }
        .onChange(of: kind) { _, new in
            if new == .appleTV && appleTVs.isEmpty && !isDiscoveringAppleTVs { discoverAppleTVs() }
        }
        .onDisappear {
            pairingTask?.cancel()
            Task { await model.cancelAppleTVPairing() }
        }
    }

    // MARK: iPhone / iPad

    @ViewBuilder private var phoneSections: some View {
        Section("USB ile") {
            StepRow(number: 1, text: "iPhone veya iPad'i USB kablosuyla Mac'e bağlayın ve kilidini açın.")
            StepRow(number: 2, text: "Cihazda “Bu bilgisayara güvenilsin mi?” sorulunca Güven'e dokunun ve cihaz parolasını girin.")
            StepRow(number: 3, text: "Cihaz birkaç saniye içinde Cihazlar listesinde görünür.")
        }
        Section {
            StepRow(number: 4, text: "Geliştirici sertifikasıyla imzalanmış uygulamaları açabilmek için cihazda Ayarlar › Gizlilik ve Güvenlik › Geliştirici Modu'nu açın ve cihazı yeniden başlatın. Bu seçenek, cihaz bir Mac'e bağlandıktan sonra görünür.")
        } header: {
            Text("İlk kurulumdan önce")
        }
        Section {
            StepRow(number: 1, text: "Mac'i ve cihazı aynı ağa bağlayın; cihazda Geliştirici Modu açık olmalı.")
            StepRow(number: 2, text: "“Kablosuz Eşleştir”e tıklayın. Mac, cihazda Ayarlar › Gizlilik ve Güvenlik › Geliştirici Modu › Aygıtlar bölümünde “Preen” adıyla görünür.")
            StepRow(number: 3, text: "Cihazda Preen'i seçin ve burada görünen 6 haneli kodu cihaza girin.")
            phonePairingControls
        } header: {
            Text("Kablosuz (iOS 27 ve sonrası)")
        } footer: {
            if let phoneMessage {
                Label(phoneMessage,
                      systemImage: phonePairingSucceeded ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(phonePairingSucceeded ? Color.green : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Daha eski sistemlerde cihaz USB ile bağlıyken Cihazlar'da “Wi-Fi Bağlantısını Etkinleştir”e tıklayın.")
            }
        }
    }

    @ViewBuilder private var phonePairingControls: some View {
        if let code = phonePairingCode, phonePairingState == "showingCode" {
            LabeledContent("Cihaza girilecek kod") {
                Text(verbatim: code)
                    .font(.title2.monospacedDigit().weight(.semibold))
                    .textSelection(.enabled)
                    .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
            }
        }
        HStack {
            if isPairingPhone {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(phonePairingState == "showingCode"
                         ? "Kodun girilmesi bekleniyor…"
                         : "Cihazda Preen'in seçilmesi bekleniyor…")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer()
            if isPairingPhone {
                Button("Vazgeç") { cancelPhonePairing() }
            } else {
                Button("Kablosuz Eşleştir") { startPhonePairing() }
                    .disabled(isPairingAppleTV)
            }
        }
    }

    private var isPairingPhone: Bool {
        phonePairingState == "advertising" || phonePairingState == "showingCode"
    }

    // MARK: iPhone / iPad wireless pairing

    private func startPhonePairing() {
        pairingTask?.cancel()
        pairingTask = Task {
            phonePairingState = "advertising"
            phonePairingCode = nil
            phoneMessage = nil
            phonePairingSucceeded = false
            do {
                try await model.startDevicePairing()
                while !Task.isCancelled {
                    let status = try await model.appleTVPairingStatus()
                    switch status.state {
                    case "advertising":
                        phonePairingState = "advertising"
                    case "showingCode":
                        phonePairingState = "showingCode"
                        phonePairingCode = status.code
                    case "paired":
                        phonePairingState = "idle"
                        phonePairingCode = nil
                        phonePairingSucceeded = true
                        phoneMessage = String(localized: "\(status.name ?? "Cihaz") eşleştirildi; Wi-Fi'de uygulama kurabilirsiniz.")
                        await model.refreshDevices(showIndicator: false)
                        return
                    case "error":
                        throw DeviceServiceError.backend(status.message
                            ?? String(localized: "Cihaz eşleştirilemedi."))
                    case "idle":
                        phonePairingState = "idle"
                        return
                    default:
                        break
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
            } catch is CancellationError {
                return
            } catch {
                phonePairingState = "idle"
                phonePairingCode = nil
                phoneMessage = describe(error)
            }
        }
    }

    private func cancelPhonePairing() {
        pairingTask?.cancel()
        phonePairingState = "idle"
        phonePairingCode = nil
        Task { await model.cancelAppleTVPairing() }
    }

    // MARK: Apple TV

    @ViewBuilder private var appleTVSections: some View {
        Section("Hazırlık") {
            StepRow(number: 1, text: "Apple TV ile Mac aynı yerel ağda olmalı. Ağ, Bonjour (mDNS) ve IPv6 yerel trafiğine izin vermeli; VPN veya iCloud Özel Geçiş açıksa kapatın.")
            StepRow(number: 2, text: "Apple TV'de Ayarlar › Kumandalar ve Aygıtlar › Remote Uygulaması ve Aygıtlar ekranını açın ve eşleştirme bitene kadar açık bırakın.")
        }

        Section {
            if appleTVs.isEmpty {
                HStack {
                    if isDiscoveringAppleTVs {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Apple TV aranıyor…").foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        Text("Eşleştirme ekranı açık bir Apple TV bulunamadı.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Yeniden Ara") { discoverAppleTVs() }
                        .disabled(isDiscoveringAppleTVs)
                }
            } else {
                Picker("Apple TV", selection: $selectedAppleTVID) {
                    ForEach(appleTVs) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .disabled(isPairingAppleTV)

                if appleTVPairingState == "awaitingPin" {
                    LabeledContent("Ekrandaki kod") {
                        HStack {
                            TextField("Ekrandaki kod", text: $pairingCode, prompt: Text(verbatim: "000000"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .font(.body.monospacedDigit())
                                .frame(width: 110)
                                .focused($pinFocused)
                                .onSubmit { if pairingCode.count == 6 { submitPairingCode() } }
                                .onChange(of: pairingCode) { _, value in
                                    pairingCode = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                                }
                            Button("Gönder") { submitPairingCode() }
                                .disabled(pairingCode.count != 6)
                        }
                    }
                } else {
                    HStack {
                        if isPairingAppleTV {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(appleTVPairingState == "pairing"
                                     ? "Apple TV eşleştiriliyor…"
                                     : "Apple TV'ye bağlanılıyor…")
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                        Spacer()
                        Button("Yeniden Ara") { discoverAppleTVs() }
                            .disabled(isDiscoveringAppleTVs || isPairingAppleTV)
                        Button("Eşleştir") { startSelectedAppleTVPairing() }
                            .disabled(selectedAppleTV == nil || isPairingAppleTV || appleTVPairingSucceeded || isPairingPhone)
                    }
                }
            }
        } header: {
            Text("Eşleştirme")
        } footer: {
            if let appleTVMessage {
                Label(appleTVMessage,
                      systemImage: appleTVPairingSucceeded ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(appleTVPairingSucceeded ? Color.green : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Apple TV pairing flow

    private func discoverAppleTVs() {
        Task {
            isDiscoveringAppleTVs = true
            appleTVMessage = nil
            appleTVPairingSucceeded = false
            defer { isDiscoveringAppleTVs = false }
            do {
                let discovered = try await model.discoverAppleTVs()
                if !discovered.contains(where: { $0.id == selectedAppleTVID }) {
                    selectedAppleTVID = discovered.first?.id ?? ""
                }
                appleTVs = discovered
                if discovered.isEmpty {
                    appleTVMessage = String(localized: "Apple TV'de “Remote Uygulaması ve Aygıtlar” ekranının açık olduğundan emin olup yeniden arayın.")
                }
            } catch {
                appleTVMessage = describe(error)
            }
        }
    }

    private func startSelectedAppleTVPairing() {
        guard let selectedAppleTV else { return }
        pairingTask?.cancel()
        pairingTask = Task {
            isPairingAppleTV = true
            appleTVPairingState = "connecting"
            appleTVMessage = nil
            appleTVPairingSucceeded = false
            defer { isPairingAppleTV = false }
            do {
                try await model.startAppleTVPairing(selectedAppleTV)
                while !Task.isCancelled {
                    let status = try await model.appleTVPairingStatus()
                    let previous = appleTVPairingState
                    appleTVPairingState = status.state
                    switch status.state {
                    case "connecting":
                        appleTVMessage = String(localized: "Apple TV'ye bağlanılıyor…")
                    case "awaitingPin":
                        appleTVMessage = String(localized: "Apple TV ekranında görünen 6 haneli kodu girin.")
                        if previous != "awaitingPin" { pinFocused = true }
                    case "pairing":
                        appleTVMessage = String(localized: "Kod gönderildi; Apple TV eşleştiriliyor…")
                    case "paired":
                        appleTVPairingSucceeded = true
                        appleTVMessage = String(localized: "Apple TV eşleştirildi ve Cihazlar listesine eklendi.")
                        pairingCode = ""
                        await model.refreshDevices(showIndicator: false)
                        return
                    case "error":
                        throw DeviceServiceError.backend(status.message
                            ?? String(localized: "Apple TV eşleştirilemedi."))
                    case "idle":
                        return
                    default:
                        break
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
            } catch is CancellationError {
                return
            } catch {
                appleTVPairingState = "error"
                appleTVMessage = describe(error)
            }
        }
    }

    private func submitPairingCode() {
        let pin = pairingCode
        Task {
            do {
                try await model.submitAppleTVPairingPIN(pin)
                appleTVPairingState = "pairing"
                appleTVMessage = String(localized: "Kod gönderildi; Apple TV eşleştiriliyor…")
            } catch {
                appleTVMessage = describe(error)
            }
        }
    }
}

/// A numbered instruction line used in setup sheets and the signing guide.
struct StepRow: View {
    let number: Int
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number)")
                .font(.callout.monospacedDigit())
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .trailing)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
