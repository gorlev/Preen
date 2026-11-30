// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// Import a signing identity: a .p12 (with password) and a matching
/// .mobileprovision. The certificate's name, team and expiry are parsed from
/// the files with Security.framework.
struct ImportCertificateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    @State private var p12URL: URL?
    @State private var provisionURL: URL?
    @State private var password = ""
    @State private var isImporting = false
    @State private var errorText: String?

    /// Installing always needs a profile, so both files are required.
    private var canImport: Bool { p12URL != nil && provisionURL != nil && !isImporting }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    FilePickerRow(title: "Sertifika (.p12)", url: $p12URL, allowedTypes: [.p12Type])
                    SecureField("Parola", text: $password, prompt: Text("Dışa aktarırken belirlediğiniz parola"))
                    FilePickerRow(title: "Provizyon profili", url: $provisionURL,
                                  allowedTypes: [.mobileProvisionType])
                } header: {
                    Text("Sertifika İçe Aktar")
                } footer: {
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Text("Profil, sertifikayla aynı takıma ait olmalı ve kuracağınız cihazların UDID'lerini içermeli. Apple TV için tvOS profili gerekir.")
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent()

            HStack {
                Button("İmzalama Rehberi") { openWindow(id: GuideWindow.id) }
                if isImporting {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Okunuyor…").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                Button("Vazgeç") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isImporting)
                Button("İçe Aktar") { performImport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canImport)
            }
            .padding(20)
        }
        .frame(width: 500)
        .noInitialFocus()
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
                router.show(.certificates)
                dismiss()
            } catch {
                errorText = describe(error)
                isImporting = false
            }
        }
    }
}

/// A form row that shows the chosen file and opens the open panel. A file can
/// also be dropped onto the row.
private struct FilePickerRow: View {
    let title: LocalizedStringKey
    @Binding var url: URL?
    let allowedTypes: [UTType]
    @State private var importing = false
    @State private var isTargeted = false

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                if let url {
                    Label(url.lastPathComponent, systemImage: "doc")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(url.lastPathComponent)
                } else {
                    Text("Seçilmedi").foregroundStyle(.secondary)
                }
                Button("Seç…") { importing = true }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: allowedTypes) { result in
            if case .success(let picked) = result { url = picked }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let wanted = Set(allowedTypes.compactMap(\.preferredFilenameExtension))
            guard let first = urls.first(where: { wanted.contains($0.pathExtension.lowercased()) }) else {
                return false
            }
            url = first
            return true
        } isTargeted: { isTargeted = $0 }
        .listRowBackground(isTargeted ? Color.accentColor.opacity(0.12) : nil)
    }
}

extension UTType {
    static let p12Type = UTType(filenameExtension: "p12") ?? .data
    static let mobileProvisionType = UTType(filenameExtension: "mobileprovision") ?? .data
    static let ipaType = UTType(filenameExtension: "ipa") ?? .data
    static let dylibType = UTType(filenameExtension: "dylib") ?? .data
}
