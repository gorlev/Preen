// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// Import a signing identity: a .p12 (with password) and a matching
/// .mobileprovision. The certificate's name, team and expiry are parsed from
/// the files with Security.framework.
struct ImportCertificateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var p12URL: URL?
    @State private var provisionURL: URL?
    @State private var password = ""
    @State private var isImporting = false
    @State private var errorText: String?

    private var canImport: Bool { p12URL != nil && !isImporting }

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
                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red)
                }
            }
            .padding(20)

            Divider()
            HStack {
                if isImporting {
                    ProgressView().controlSize(.small)
                    Text("Okunuyor…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("İptal") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isImporting)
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
        guard let p12URL else { return }
        errorText = nil
        isImporting = true
        Task {
            do {
                try await model.importCertificate(p12URL: p12URL, password: password,
                                                  provisionURL: provisionURL)
                isImporting = false
                dismiss()
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                isImporting = false
            }
        }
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
    static let dylibType = UTType(filenameExtension: "dylib") ?? .data
}
