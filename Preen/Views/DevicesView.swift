// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var showPairing = false
    @State private var wifiMessage: String?

    private func enableWifi(_ device: Device) {
        Task {
            do {
                try await model.enableWifi(device)
                wifiMessage = String(localized: "\(device.name) için Wi-Fi bağlantısı etkinleştirildi. USB'yi çıkardıktan sonra aynı ağda görünecektir.")
            } catch {
                wifiMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    var body: some View {
        Group {
            if model.devices.isEmpty {
                EmptyStateView(
                    symbol: "iphone.slash",
                    title: model.isScanningDevices ? "Cihazlar aranıyor…" : "Cihaz bulunamadı",
                    message: "USB ile bir iPhone/iPad bağla veya bir Apple TV'yi kablosuz eşleştir, sonra yeniden tara.",
                    actionTitle: "Yeniden Tara",
                    action: { Task { await model.refreshDevices() } }
                )
            } else {
                List {
                    ForEach(model.devices) { device in
                        DeviceRow(device: device) { enableWifi(device) }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Cihazlar")
        .alert("Wi-Fi", isPresented: Binding(
            get: { wifiMessage != nil }, set: { if !$0 { wifiMessage = nil } })) {
            Button("Tamam", role: .cancel) { wifiMessage = nil }
        } message: { Text(wifiMessage ?? "") }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Yeniden Tara", systemImage: "arrow.clockwise") {
                    Task { await model.refreshDevices() }
                }
                .disabled(model.isScanningDevices)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Cihaz Ekle", systemImage: "plus") { showPairing = true }
            }
        }
        .overlay(alignment: .top) {
            if model.isScanningDevices {
                ProgressView().controlSize(.small).padding(6)
            }
        }
        .task {
            // Live-refresh while the Devices view is visible so plugging in or
            // unplugging a device is reflected without a manual rescan. Pause while
            // an install is running to avoid concurrent backend calls.
            while !Task.isCancelled {
                if !model.jobs.contains(where: { !$0.isFinished }) {
                    await model.refreshDevices(showIndicator: false)
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .sheet(isPresented: $showPairing) { AddDeviceSheet() }
    }
}

struct DeviceRow: View {
    let device: Device
    var onEnableWifi: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.kind.symbol)
                .font(.system(size: 30))
                .foregroundStyle(device.isConnected ? Color.accentColor : Color.secondary)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(device.name).fontWeight(.semibold)
                Text(device.osVersion.isEmpty
                     ? device.kind.label
                     : "\(device.kind.label) · \(device.kind.osName) \(device.osVersion)")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Badge(text: device.connection.label, systemImage: device.connection.symbol,
                          color: .secondary)
                    Badge(text: device.isPaired ? "Eşleşti" : "Eşleşmedi",
                          systemImage: device.isPaired ? "link" : "link.badge.plus",
                          color: device.isPaired ? .green : .orange)
                }
            }
            Spacer()
            Circle()
                .fill(device.isConnected ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 9, height: 9)
            Text(device.isConnected ? "Bağlı" : "Çevrimdışı")
                .font(.caption).foregroundStyle(.secondary)
            // Wi-Fi visibility can only be toggled while connected over USB.
            if device.connection == .usb {
                Menu {
                    Button("Wi-Fi bağlantısını etkinleştir", systemImage: "wifi", action: onEnableWifi)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(.vertical, 6)
    }
}

/// Explains how to connect each device type and lists any already visible on
/// the network.
struct AddDeviceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var appleTVs: [AppleTVPairingCandidate] = []
    @State private var selectedAppleTVID = ""
    @State private var pairingCode = ""
    @State private var isDiscoveringAppleTVs = false
    @State private var isPairingAppleTV = false
    @State private var appleTVPairingState = "idle"
    @State private var appleTVMessage: String?
    @State private var appleTVPairingSucceeded = false
    @State private var pairingTask: Task<Void, Never>?

    private var networkDevices: [Device] {
        model.devices.filter { $0.connection == .wireless }
    }

    private var selectedAppleTV: AppleTVPairingCandidate? {
        appleTVs.first { $0.id == selectedAppleTVID }
    }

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
                    appleTVMessage = String(localized: "Eşleştirme modunda Apple TV bulunamadı. Apple TV'de “Remote Uygulaması ve Aygıtlar” ekranını açık bırakıp yeniden ara.")
                }
            } catch {
                appleTVMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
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
                    appleTVPairingState = status.state
                    switch status.state {
                    case "connecting":
                        appleTVMessage = String(localized: "Apple TV'ye bağlanılıyor…")
                    case "awaitingPin":
                        appleTVMessage = String(localized: "Kod artık Apple TV ekranında görünmeli. 6 haneli kodu aşağıya gir.")
                    case "pairing":
                        appleTVMessage = String(localized: "Kod gönderildi; Apple TV eşleştiriliyor…")
                    case "paired":
                        appleTVPairingSucceeded = true
                        appleTVMessage = String(localized: "Apple TV eşleştirildi. Artık Preen üzerinden bağlanabilirsin.")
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
                appleTVMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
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
                appleTVMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text("Cihaz Ekle").font(.headline)
                    Text("Bağlı ve eşleştirilmiş cihazlar Cihazlar listesinde otomatik görünür.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            DeviceHelpBox(icon: "iphone", title: "iPhone / iPad") {
                Label("USB kabloyla bağla, kilidini aç ve \"Bu Bilgisayara Güven\"e dokun.",
                      systemImage: "1.circle.fill")
                Label("Kablosuz için: USB'yle bağlıyken cihaz satırındaki menüden \"Wi-Fi bağlantısını etkinleştir\"i seç.",
                      systemImage: "2.circle.fill")
            }

            DeviceHelpBox(icon: "appletv", title: "Apple TV") {
                Label("Apple TV ve Mac aynı yerel ağda olmalı; ağ IPv6 ve mDNS/Bonjour trafiğine izin vermeli.", systemImage: "1.circle.fill")
                Label("Apple TV'de: Ayarlar › Kumandalar ve Aygıtlar › Remote Uygulaması ve Aygıtlar. Bu ekranı açık bırak.",
                      systemImage: "2.circle.fill")
                Label("Aşağıdan Apple TV'yi seçip eşleştirmeyi başlat. Bağlantı kurulunca televizyonda görünen 6 haneli kodu gir.",
                      systemImage: "3.circle.fill")

                HStack {
                    Button("Apple TV'leri Ara", systemImage: "magnifyingglass") {
                        discoverAppleTVs()
                    }
                    .disabled(isDiscoveringAppleTVs || isPairingAppleTV)
                    if isDiscoveringAppleTVs {
                        ProgressView().controlSize(.small)
                        Text("Apple TV'ler aranıyor…").foregroundStyle(.secondary)
                    }
                }

                if !appleTVs.isEmpty {
                    Picker("Apple TV", selection: $selectedAppleTVID) {
                        ForEach(appleTVs) { device in
                            Text(device.name).tag(device.id)
                        }
                    }

                    if !isPairingAppleTV {
                        Button("Eşleştirmeyi Başlat", systemImage: "link.badge.plus") {
                            startSelectedAppleTVPairing()
                        }
                        .disabled(selectedAppleTV == nil)
                    } else if appleTVPairingState != "awaitingPin" {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(appleTVPairingState == "pairing"
                                 ? "Apple TV eşleştiriliyor…"
                                 : "Apple TV'ye bağlanılıyor…")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if appleTVPairingState == "awaitingPin" {
                        TextField("6 haneli kod", text: $pairingCode)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 150)
                            .onChange(of: pairingCode) { _, value in
                                pairingCode = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                            }
                        Button("Kodu Gönder", systemImage: "arrow.up.circle") {
                            submitPairingCode()
                        }
                        .disabled(pairingCode.count != 6)
                    }
                }

                if let appleTVMessage {
                    Label(appleTVMessage,
                          systemImage: appleTVPairingSucceeded ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(appleTVPairingSucceeded ? .green : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !networkDevices.isEmpty {
                Text("Ağda görünen cihazlar").font(.caption).foregroundStyle(.secondary)
                ForEach(networkDevices) { device in
                    HStack(spacing: 10) {
                        Image(systemName: device.kind.symbol).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name).fontWeight(.medium)
                            Text(device.osVersion.isEmpty
                                 ? device.kind.label
                                 : "\(device.kind.osName) \(device.osVersion)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Badge(text: "Hazır", systemImage: "checkmark.circle.fill", color: .green)
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            HStack {
                if model.isScanningDevices { ProgressView().controlSize(.small) }
                Spacer()
                Button("Yeniden Tara") { Task { await model.refreshDevices() } }
                Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 540)
        .task { discoverAppleTVs() }
        .onDisappear {
            pairingTask?.cancel()
            Task { await model.cancelAppleTVPairing() }
        }
    }
}

private struct DeviceHelpBox<Content: View>: View {
    let icon: String
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.subheadline).fontWeight(.semibold)
            content.font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}
