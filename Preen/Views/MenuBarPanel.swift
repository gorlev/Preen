// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// The panel under the menu bar icon: running jobs, the apps that have an
/// update, and the installs that renew next. It is the whole of Preen while
/// no window is open, so everything urgent can be started from here.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(AppUpdater.self) private var updater
    /// Closes the panel before something else opens.
    var close: () -> Void = {}
    @State private var isChecking = false
    /// The outcome of the last "all" action, when something was left out.
    @State private var report: BatchReport?

    private static let maxRefreshes = 4

    private var updates: [(app: LibraryApp, update: AvailableUpdate)] {
        model.library.compactMap { app in model.update(for: app).map { (app, $0) } }
    }

    /// Those that could be updated now.
    private var phonesToUpdate: [Device] {
        model.devices.filter { $0.isConnected && model.phonesToUpdate.contains($0.udid) }
    }

    private var runningJobs: [InstallJob] { model.jobs.filter { !$0.isFinished } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let version = updater.availableVersion { preenUpdate(version) }
                    ForEach(phonesToUpdate) { phoneUpdate($0) }
                    if let report { reportNote(report) }
                    if !runningJobs.isEmpty { jobsSection }
                    if !updates.isEmpty { updatesSection }
                    refreshesSection
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            footer
        }
        .frame(width: 340)
        .task {
            // The list says which devices are connected, so look once.
            if !SnapshotMode.isActive && model.activeJobCount == 0 {
                await model.refreshDevices(showIndicator: false)
            }
        }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Preen").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isChecking || model.isRefreshing {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(Text("Denetleniyor…"))
            } else {
                Button("Şimdi Denetle", systemImage: "arrow.clockwise") { checkNow() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Güncellemeleri ve yenilenecek kurulumları denetle")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var status: String {
        if isChecking || model.isRefreshing { return String(localized: "Denetleniyor…") }
        if model.activeJobCount > 0 { return String(localized: "\(model.activeJobCount) iş sürüyor") }
        let count = updates.count + phonesToUpdate.count + (updater.availableVersion == nil ? 0 : 1)
        if count > 0 { return String(localized: "\(count) güncelleme var") }
        // Nothing has been compared while checks are off or no app is known.
        if !UpdateSettings.isEnabled || model.library.isEmpty { return String(localized: "Menü çubuğunda çalışıyor") }
        return String(localized: "Tüm uygulamalar güncel")
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Preen'i Aç") { showWindow() }
            Spacer()
            Button("Ayarlar…", systemImage: "gearshape") {
                close()
                SettingsWindow.open()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Ayarlar")
            .keyboardShortcut(",")
            Button("Preen'den Çık", systemImage: "power") { NSApp.terminate(nil) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Preen'den çık; güncelleme denetimi ve otomatik yenileme durur")
                .keyboardShortcut("q")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: Sections

    private func preenUpdate(_ version: String) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Preen \(version) hazır").fontWeight(.medium)
                Text("Preen'in yeni sürümü")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("Güncelle…") {
                close()
                updater.checkForUpdates()
            }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func phoneUpdate(_ device: Device) -> some View {
        HStack(spacing: 10) {
            Image(systemName: device.kind.symbol)
                .font(.title2)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.kind.naming("iPhone'daki Preen güncellenebilir")).fontWeight(.medium).lineLimit(1)
                Text(verbatim: device.name)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("Güncelle…") {
                router.deviceSelection = device.udid
                router.show(.devices)
                router.present(.phoneClient(device))
                showWindow()
            }
            .controlSize(.small)
        }
    }

    private var jobsSection: some View {
        section("Etkinlik") {
            ForEach(runningJobs) { job in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(job.appName).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(job.message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    ProgressView(value: job.progress)
                        .controlSize(.small)
                        .accessibilityLabel(Text(job.appName))
                }
            }
        }
    }

    private var updatesSection: some View {
        section("Güncellemeler", action: updates.count > 1 ? ("Tümünü Güncelle", { show(model.updateAll()) }) : nil) {
            ForEach(updates, id: \.app.id) { app, update in
                HStack(spacing: 10) {
                    Button {
                        router.showLibrary(selecting: app.id)
                        showWindow()
                    } label: {
                        HStack(spacing: 10) {
                            RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name).lineLimit(1)
                                Text(verbatim: updateDetail(app, update))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Kütüphanede göster")
                    Button("Güncelle…") {
                        router.showLibrary(selecting: app.id)
                        router.presentUpdate(update, for: app, model: model)
                        showWindow()
                    }
                    .controlSize(.small)
                    .accessibilityLabel(Text("\(app.name) uygulamasını güncelle"))
                    .accessibilityValue(Text(verbatim: updateDetail(app, update)))
                }
            }
        }
    }

    /// The versions, and the platform: an app's iOS and tvOS builds often
    /// share a name.
    private func updateDetail(_ app: LibraryApp, _ update: AvailableUpdate) -> String {
        let versions = "\(update.installedVersion ?? app.version) → \(update.version.version)"
        return app.platform.map { "\(versions) · \($0.shortLabel)" } ?? versions
    }

    @ViewBuilder private var refreshesSection: some View {
        let upcoming = model.upcomingRefreshes
        section("Yenilenecek Kurulumlar", action: upcoming.isEmpty ? nil : ("Tümünü Yenile", { show(model.refreshAll()) })) {
            if upcoming.isEmpty {
                Text("Yenilenecek kurulum yok")
                    .foregroundStyle(.secondary)
            }
            ForEach(upcoming.prefix(Self.maxRefreshes)) { record in
                HStack(spacing: 8) {
                    Image(systemName: record.deviceKind.symbol)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(record.appName).lineLimit(1)
                        Text(record.deviceName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(expiryText(record))
                        .font(.subheadline)
                        .foregroundStyle(expiryColor(record))
                }
                .accessibilityElement(children: .combine)
                .help(record.refreshProblem ?? "")
            }
            if upcoming.count > Self.maxRefreshes {
                Text("ve \(upcoming.count - Self.maxRefreshes) kurulum daha")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func show(_ report: BatchReport) {
        self.report = report.skipped.isEmpty && report.queued > 0 ? nil : report
    }

    private func reportNote(_ report: BatchReport) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(report.title).fontWeight(.medium)
                ForEach(report.skipped, id: \.self) { line in
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Button("Kapat", systemImage: "xmark") { self.report = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
    }

    private func section<Content: View>(_ title: LocalizedStringKey,
                                        action: (title: LocalizedStringKey, run: () -> Void)? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                if let action {
                    Spacer()
                    Button(action.title, action: action.run)
                        .buttonStyle(.link)
                        .font(.subheadline)
                }
            }
            content()
        }
    }

    // MARK: Actions

    private func checkNow() {
        isChecking = true
        Task {
            await model.refreshDevices(showIndicator: false)
            await model.refreshDueInstalls()
            await model.checkForUpdatesNow()
            isChecking = false
        }
    }

    private func showWindow() {
        close()
        MainWindow.open()
    }

    private func expiryText(_ record: InstallRecord) -> String {
        guard let expiry = record.expiresAt else { return "" }
        if expiry < Date() { return String(localized: "süresi doldu") }
        return expiry.formatted(.relative(presentation: .named))
    }

    private func expiryColor(_ record: InstallRecord) -> Color {
        if record.isExpired { return .red }
        return model.isDue(record) ? .orange : .secondary
    }
}
