// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The apps on a connected device, for the device page: Preen's installs
/// first, then apps sideloaded by other tools; App Store apps only on request.
/// Each can be removed after a confirmation; sideloaded apps can be opened
/// with JIT.
struct DeviceAppsSection: View {
    @Environment(AppModel.self) private var model
    let device: Device
    @State private var showsAllApps = false
    @State private var pendingRemoval: DeviceApp?
    @State private var removalError: String?
    @State private var removing: Set<String> = []
    @State private var jitRequest: JITIntro.Request?
    @State private var dataApp: DeviceApp?

    private var list: DeviceAppList? { model.appList(for: device) }

    /// Preen's installs, then other sideloaded apps, then (when expanded)
    /// App Store apps; alphabetical within each group.
    private var visibleApps: [DeviceApp] {
        let apps = list?.apps ?? []
        let preen = apps.filter { model.isInstalledByPreen($0, on: device) }
        let sideloaded = apps.filter { $0.isSideloaded && !model.isInstalledByPreen($0, on: device) }
        let store = apps.filter { !$0.isSideloaded && !model.isInstalledByPreen($0, on: device) }
        return preen + sideloaded + (showsAllApps ? store : [])
    }

    private var storeAppCount: Int {
        (list?.apps ?? []).filter { !$0.isSideloaded && !model.isInstalledByPreen($0, on: device) }.count
    }

    var body: some View {
        Section {
            content
        } header: {
            HStack {
                Text("Uygulamalar")
                Spacer()
                if list?.isLoading == true {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text("Uygulamalar okunuyor…"))
                } else if list?.loadedAt != nil {
                    Button("Uygulamaları Yeniden Listele", systemImage: "arrow.clockwise") { load() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Uygulamaları yeniden listele (⌘R)")
                }
            }
        } footer: {
            if model.freeAccountApps(on: device) != nil {
                Text("Ücretsiz Apple ID ile imzalanan uygulamalardan bir cihazda aynı anda en fazla 3 tanesi kurulu olabilir. Sınır, hangi araçla kurulduğuna bakılmaksızın ücretsiz hesapla imzalanmış uygulamaları sayar; Preen yalnızca oturum açtığınız hesapla imzalananları tanıyabilir.")
            }
        }
        .task(id: device.udid) {
            // List once when the page opens; the button and ⌘R list again.
            if list?.loadedAt == nil { await model.loadInstalledApps(for: device) }
        }
        .confirmationDialog(
            String(localized: "“\(pendingRemoval?.name ?? "")” \(device.name) cihazından kaldırılsın mı?"),
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval
        ) { app in
            Button("Kaldır", role: .destructive) { remove(app) }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Uygulama ve cihazdaki tüm verileri silinir. Bu işlem geri alınamaz.")
        }
        .alert("Uygulama kaldırılamadı", isPresented: Binding(
            get: { removalError != nil }, set: { if !$0 { removalError = nil } })) {
            Button("Tamam", role: .cancel) {}
        } message: { Text(removalError ?? "") }
        .jitIntro($jitRequest)
        .sheet(item: $dataApp) { AppDataSheet(app: $0, device: device) }
        .onAppear {
            if SnapshotMode.page == "appData" { dataApp = visibleApps.first(where: \.isDebuggable) }
        }
    }

    @ViewBuilder private var content: some View {
        if let error = list?.error {
            HStack(alignment: .firstTextBaseline) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Listele") { load() }
            }
        } else if list?.loadedAt == nil {
            HStack {
                if list?.isLoading == true {
                    Text("Uygulamalar okunuyor…").foregroundStyle(.secondary)
                } else {
                    Text("Bu cihaza kurulu uygulamaları görmek için listeleyin.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Listele") { load() }
                    .disabled(list?.isLoading == true)
            }
        }

        if let freeApps = model.freeAccountApps(on: device) {
            LabeledContent("Ücretsiz hesap") {
                Text("\(freeApps.count) / \(AppModel.freeAccountAppLimit) uygulama kullanılıyor")
                    .foregroundStyle(freeApps.count >= AppModel.freeAccountAppLimit ? Color.orange : Color.secondary)
            }
        }

        if list?.loadedAt != nil {
            if visibleApps.isEmpty {
                Text("Preen veya başka bir araçla kurulmuş uygulama yok.")
                    .foregroundStyle(.secondary)
            }
            ForEach(visibleApps) { app in
                DeviceAppRow(app: app,
                             isPreen: model.isInstalledByPreen(app, on: device),
                             library: model.libraryApp(for: app),
                             isRemoving: removing.contains(app.bundleIdentifier),
                             jitStage: jitStage(for: app),
                             canOpenWithJIT: app.isDebuggable && model.jitSession == nil,
                             onOpenWithJIT: { openWithJIT(app) },
                             onStopJIT: { model.stopJIT() },
                             onShowData: { dataApp = app }) {
                    pendingRemoval = app
                }
            }
            if storeAppCount > 0 {
                Button(showsAllApps ? "Yalnızca Yan Yüklenenleri Göster"
                                    : "Tüm Uygulamaları Göster (\(storeAppCount))") {
                    showsAllApps.toggle()
                }
                .buttonStyle(.link)
            }
        }
    }

    private func load() {
        Task { await model.loadInstalledApps(for: device) }
    }

    /// The stage of opening this app with JIT, when it is the one being opened.
    private func jitStage(for app: DeviceApp) -> JITStage? {
        guard let session = model.jitSession, session.udid == device.udid,
              session.bundleIdentifier == app.bundleIdentifier else { return nil }
        return session.stage
    }

    private func openWithJIT(_ app: DeviceApp) {
        let run: () -> Void = { Task { await model.openWithJIT(app, on: device) } }
        if JITIntro.isShown { run() } else { jitRequest = JITIntro.Request(run: run) }
    }

    private func remove(_ app: DeviceApp) {
        removing.insert(app.bundleIdentifier)
        Task {
            defer { removing.remove(app.bundleIdentifier) }
            do {
                try await model.removeDeviceApp(app, from: device)
            } catch {
                removalError = describe(error)
            }
        }
    }
}

private struct DeviceAppRow: View {
    let app: DeviceApp
    let isPreen: Bool
    let library: LibraryApp?
    let isRemoving: Bool
    /// Set while this app is being opened with JIT.
    let jitStage: JITStage?
    let canOpenWithJIT: Bool
    let onOpenWithJIT: () -> Void
    let onStopJIT: () -> Void
    let onShowData: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let library {
                RemoteIcon(url: library.iconURL, symbol: library.iconSymbol,
                           tintHex: library.tintHex, size: 28)
            } else {
                // Installation_proxy gives no artwork; a neutral tile keeps rows aligned.
                AppIconView(symbol: "app.dashed", tintHex: "8E8E93", size: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name).lineLimit(1)
                    if isPreen { PreenBadge() }
                }
                Text(verbatim: jitStage?.label ?? subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(jitStage?.label ?? subtitle)
            }
            // Name, "Installed with Preen" and version read as one stop; the
            // remove button stays its own element so it is not the row's action.
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if let jitStage {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(Text(jitStage.label))
                // The debugger may wait minutes for an app that never asks.
                Button("Durdur", systemImage: "stop.circle", action: onStopJIT)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Beklemeyi durdur; uygulama açık kalır")
                    .accessibilityLabel(Text("“\(app.name)” için JIT beklemesini durdur"))
            } else if isRemoving {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(Text("Kaldırılıyor…"))
            } else {
                if app.isDebuggable {
                    // Named, not an icon alone: few people know what a bolt
                    // would mean here.
                    Button("JIT ile Aç", systemImage: "bolt", action: onOpenWithJIT)
                        .controlSize(.small)
                        .disabled(!canOpenWithJIT)
                        .help("Uygulamayı cihazda JIT etkin olarak aç")
                        .accessibilityLabel(Text("“\(app.name)” uygulamasını JIT ile aç"))
                }
                // iOS hands out the data of apps signed for development.
                if app.isDebuggable {
                    Button("Verileri…", systemImage: "externaldrive", action: onShowData)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Uygulamanın verilerini yedekle veya geri yükle")
                        .accessibilityLabel(Text("“\(app.name)” verileri"))
                }
                Button("Kaldır…", systemImage: "trash", action: onRemove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Uygulamayı cihazdan kaldır")
                    .accessibilityLabel(Text("“\(app.name)” uygulamasını kaldır"))
            }
        }
        .contextMenu {
            if app.isDebuggable {
                Button("JIT ile Aç", action: onOpenWithJIT)
                    .disabled(!canOpenWithJIT || isRemoving)
            }
            if app.isSideloaded {
                Button("Verileri…", action: onShowData).disabled(isRemoving)
            }
            Button("Bundle ID'yi Kopyala") { copyToPasteboard(app.bundleIdentifier) }
            Divider()
            Button("Kaldır…", role: .destructive, action: onRemove)
                .disabled(isRemoving || jitStage != nil)
        }
    }

    private var subtitle: String {
        app.version.isEmpty ? app.bundleIdentifier : "\(app.version) · \(app.bundleIdentifier)"
    }
}

/// Marks an app that Preen installed.
private struct PreenBadge: View {
    var body: some View {
        Text(verbatim: "Preen")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.accentColor.opacity(0.15), in: Capsule())
            .help("Preen ile kuruldu")
            .accessibilityLabel(Text("Preen ile kuruldu"))
    }
}
