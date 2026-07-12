// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var showPairing = false

    var body: some View {
        Group {
            if model.devices.isEmpty {
                EmptyStateView(
                    symbol: "iphone.slash",
                    title: "Cihaz bulunamadı",
                    message: "USB ile bir iPhone/iPad bağla veya bir Apple TV'yi kablosuz eşleştir.",
                    actionTitle: "Apple TV Eşleştir",
                    action: { showPairing = true }
                )
            } else {
                List {
                    ForEach(model.devices) { device in
                        DeviceRow(device: device)
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Cihazlar")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Apple TV Eşleştir", systemImage: "wifi") { showPairing = true }
            }
        }
        .sheet(isPresented: $showPairing) { PairAppleTVSheet() }
    }
}

struct DeviceRow: View {
    let device: Device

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
        }
        .padding(.vertical, 6)
    }
}

/// Wireless pairing flow scaffold for tvOS (mDNS discovery lands in Faz 6).
struct PairAppleTVSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "appletv.fill").font(.system(size: 44)).foregroundStyle(Color.accentColor)
            Text("Apple TV Eşleştir").font(.headline)
            Text("Apple TV'nde Ayarlar › Uzaktan Kumandalar ve Cihazlar › Uzaktan Kumanda Uygulaması ve Cihazlar menüsünü aç. Aynı ağdaki cihazlar burada listelenecek.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            ProgressView().controlSize(.small)
            Text("Cihazlar aranıyor… (Faz 6'da etkinleşecek)")
                .font(.caption).foregroundStyle(.tertiary)
            Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(30)
        .frame(width: 440)
    }
}
