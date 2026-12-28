// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Backs up the data of one app on a device and lists the backups that can be
/// put back or deleted.
struct AppDataSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let app: DeviceApp
    let device: Device

    @State private var backups: [AppDataBackup] = []
    @State private var pendingRestore: AppDataBackup?
    @State private var pendingDeletion: AppDataBackup?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent {
                        Button("Şimdi Yedekle") {
                            model.backUpData(of: app, on: device)
                            dismiss()
                        }
                    } label: {
                        Text(verbatim: app.name)
                        Text(verbatim: device.name)
                    }
                } footer: {
                    Text("Uygulamanın dosyaları ve ayarları bu Mac'e şifrelenmeden kopyalanır. Önbellek ve Anahtar Zinciri'ndeki oturumlar kopyalanmaz. Başlamadan önce cihazın kilidini açın ve uygulamayı kapatın.")
                        .foregroundStyle(.secondary)
                }

                Section("Yedekler") {
                    if backups.isEmpty {
                        Text("Henüz yedek yok.").foregroundStyle(.secondary)
                    }
                    ForEach(backups) { backup in row(backup) }
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 300, idealHeight: 360, maxHeight: 480)

            HStack {
                Spacer()
                Button("Kapat") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
        }
        .frame(width: 520)
        .noInitialFocus()
        .onAppear(perform: load)
        .onChange(of: model.appDataRevision) { load() }
        .confirmationDialog(
            String(localized: "“\(app.name)” verileri bu yedekle değiştirilsin mi?"),
            isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
            presenting: pendingRestore
        ) { backup in
            Button("Geri Yükle", role: .destructive) {
                model.restoreData(backup, to: app, on: device)
                dismiss()
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Yedekteki dosyalar cihazdakilerin üzerine yazılır. Önce uygulamayı cihazda kapatın.")
        }
        .confirmationDialog(
            String(localized: "Bu yedek silinsin mi?"),
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { backup in
            Button("Sil", role: .destructive) {
                do { try model.deleteDataBackup(backup) } catch { problem = describe(error) }
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Yedek bu Mac'ten kalıcı olarak silinir.")
        }
    }

    private func row(_ backup: AppDataBackup) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(backup.createdAt.formatted(date: .abbreviated, time: .shortened))
                Text(verbatim: detail(backup))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Geri Yükle…") { pendingRestore = backup }
                .controlSize(.small)
            Button("Sil…", systemImage: "trash") { pendingDeletion = backup }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Yedeği sil")
        }
    }

    private func detail(_ backup: AppDataBackup) -> String {
        var parts = [backup.deviceName, formatBytes(backup.sizeBytes)]
        if let version = backup.appVersion, !version.isEmpty { parts.insert(version, at: 0) }
        if backup.documentsOnly { parts.append(String(localized: "yalnızca belgeler")) }
        return parts.joined(separator: " · ")
    }

    private func load() {
        backups = SnapshotMode.isActive ? MockData.dataBackups
            : AppDataStore.standard.backups(of: app.bundleIdentifier)
    }
}
