// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Configure and kick off a sign-and-install for a store app: pick version,
/// certificate and target device.
struct InstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let app: StoreApp
    var sourceName: String? = nil
    @State private var selectedVersionID: UUID?
    @State private var selectedCertID: UUID?
    @State private var selectedDeviceID: UUID?

    private var selectedVersion: AppVersion? {
        app.versions.first { $0.id == selectedVersionID } ?? app.latest
    }
    private var selectedCert: SigningCertificate? {
        model.certificates.first { $0.id == selectedCertID } ?? model.defaultCertificate
    }
    private var connectedDevices: [Device] { model.devices.filter(\.isConnected) }
    private var selectedDevice: Device? {
        model.devices.first { $0.id == selectedDeviceID } ?? connectedDevices.first
    }

    private var canInstall: Bool {
        selectedVersion != nil && selectedCert != nil && selectedDevice != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Form {
                Section("Sürüm") {
                    Picker("Sürüm", selection: Binding(
                        get: { selectedVersionID ?? app.latest?.id },
                        set: { selectedVersionID = $0 })) {
                        ForEach(app.versions) { v in
                            Text("v\(v.version) · \(formatBytes(v.sizeBytes))").tag(Optional(v.id))
                        }
                    }
                    if let d = selectedVersion?.localizedDescription, !d.isEmpty {
                        Text(d).font(.caption).foregroundStyle(.secondary)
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
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("İptal") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("İmzala & Kur") {
                    if let v = selectedVersion, let c = selectedCert, let d = selectedDevice {
                        model.signAndInstall(app, version: v, certificate: c, device: d,
                                             sourceName: sourceName)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canInstall)
            }
            .padding(20)
        }
        .frame(width: 500, height: 520)
    }

    private var header: some View {
        HStack(spacing: 12) {
            RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.title3).fontWeight(.semibold)
                Text(app.developerName).font(.callout).foregroundStyle(.secondary)
                Text(app.bundleIdentifier).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(20)
    }
}
