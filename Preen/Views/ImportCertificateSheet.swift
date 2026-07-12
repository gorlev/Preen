// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// Import a signing identity: a .p12 (with password) and a matching
/// .mobileprovision. Faz 1 collects the files and adds a placeholder entry;
/// Faz 3 parses them for real (team, expiry, entitlements).
struct ImportCertificateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var p12URL: URL?
    @State private var provisionURL: URL?
    @State private var password = ""
    @State private var displayName = ""

    private var canImport: Bool { p12URL != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text("Sertifika İçe Aktar").font(.headline)
                    Text(".p12 anahtar/sertifika ve .mobileprovision profilini seç.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            Divider()

            VStack(alignment: .leading, spacing: 14) {
                FilePickerRow(title: "Sertifika (.p12)", symbol: "key.fill",
                              url: $p12URL, allowedTypes: [.p12Type])
                SecureField("p12 parolası (varsa)", text: $password)
                    .textFieldStyle(.roundedBorder)
                FilePickerRow(title: "Profil (.mobileprovision)", symbol: "doc.badge.gearshape",
                              url: $provisionURL, allowedTypes: [.mobileProvisionType])
                TextField("Görünen ad (opsiyonel)", text: $displayName)
                    .textFieldStyle(.roundedBorder)
            }
            .padding(20)

            Divider()
            HStack {
                Spacer()
                Button("İptal") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("İçe Aktar") { performImport() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canImport)
            }
            .padding(20)
        }
        .frame(width: 480)
    }

    private func performImport() {
        // Faz 1: create a placeholder identity. Faz 3 replaces this with real parsing.
        let name = displayName.isEmpty
            ? (p12URL?.deletingPathExtension().lastPathComponent ?? "İçe Aktarılan Sertifika")
            : displayName
        let cert = SigningCertificate(
            name: name,
            teamName: displayName.isEmpty ? "Bilinmeyen Takım" : displayName,
            teamIdentifier: "XXXXXXXXXX",
            expirationDate: MockData.daysFromNow(365),
            platform: .development,
            hasProvisioningProfile: provisionURL != nil
        )
        model.importCertificate(cert)
        dismiss()
    }
}

/// A labeled "Choose file…" row that opens an NSOpenPanel via `.fileImporter`.
private struct FilePickerRow: View {
    let title: String
    let symbol: String
    @Binding var url: URL?
    let allowedTypes: [UTType]
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).fontWeight(.medium)
            HStack {
                Image(systemName: symbol).foregroundStyle(.secondary)
                Text(url?.lastPathComponent ?? "Dosya seçilmedi")
                    .foregroundStyle(url == nil ? .secondary : .primary)
                    .lineLimit(1)
                Spacer()
                Button("Seç…") { importing = true }
            }
            .padding(10)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: allowedTypes) { result in
            if case .success(let picked) = result { url = picked }
        }
    }
}

extension UTType {
    static let p12Type = UTType(filenameExtension: "p12") ?? .data
    static let mobileProvisionType = UTType(filenameExtension: "mobileprovision") ?? .data
    static let ipaType = UTType(filenameExtension: "ipa") ?? .data
}
