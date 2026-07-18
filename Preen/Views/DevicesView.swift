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
                Text("\(device.kind.label) · \(device.kind.osName) \(device.osVersion)")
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

    private var networkDevices: [Device] {
        model.devices.filter { $0.connection == .wireless }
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
                Label("Apple TV ve Mac aynı Wi-Fi ağında olmalı.", systemImage: "1.circle.fill")
                Label("Apple TV'de: Ayarlar › Genel › AirPlay ve HomeKit › \"Uygulamalar ve Cihazlar\".",
                      systemImage: "2.circle.fill")
                Label("Not: tvOS 17+ cihazlar yalnızca Xcode'un kullandığı yeni bağlantı yöntemiyle görünebilir; klasik yöntemi kullanan Preen ve Apple Configurator bunları henüz göremeyebilir.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            if !networkDevices.isEmpty {
                Text("Ağda görünen cihazlar").font(.caption).foregroundStyle(.secondary)
                ForEach(networkDevices) { device in
                    HStack(spacing: 10) {
                        Image(systemName: device.kind.symbol).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name).fontWeight(.medium)
                            Text("\(device.kind.osName) \(device.osVersion)")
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
        .frame(width: 480)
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
