// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum DeviceLogWindow {
    static let id = "device-log"
    /// The device the window shows; set before opening it from a device page.
    static let deviceKey = "preen.deviceLog.udid"
}

/// A live device log stream with a filter, kept in memory up to a limit.
@Observable
@MainActor
final class DeviceLogSession {
    struct Line: Identifiable {
        let id: Int
        let text: String
        let level: Level
    }

    enum Level { case normal, warning, error }

    private(set) var lines: [Line] = []
    private(set) var isRunning = false
    private(set) var isStarting = false
    private(set) var dropped = 0
    var error: String?
    var isPaused = false

    private var nextID = 0
    private var pollTask: Task<Void, Never>?
    private static let maxLines = 10_000

    func start(udid: String) {
        stop()
        error = nil
        isStarting = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try DeviceService.startSyslog(udid: udid)
                }.value
                isStarting = false
                isRunning = true
                poll()
            } catch {
                isStarting = false
                self.error = describe(error)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        if isRunning || isStarting { DeviceService.stopSyslog() }
        isRunning = false
    }

    func clear() {
        lines.removeAll()
        dropped = 0
    }

    private func poll() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let batch = await Task.detached { DeviceService.readSyslog(maxLines: 2000) }.value
                guard let self else { return }
                if !self.isPaused { self.append(batch.lines) }
                self.dropped += batch.dropped
                if !batch.isRunning {
                    self.isRunning = false
                    self.error = batch.error ?? String(localized: "Günlük akışı durdu.")
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func append(_ texts: [String]) {
        guard !texts.isEmpty else { return }
        for text in texts {
            lines.append(Line(id: nextID, text: text, level: Self.level(of: text)))
            nextID += 1
        }
        if lines.count > Self.maxLines {
            lines.removeFirst(lines.count - Self.maxLines)
        }
    }

    private static func level(of line: String) -> Level {
        if line.contains("<Error>") || line.contains("<Fault>") || line.contains("<Critical>") { return .error }
        if line.contains("<Warning>") { return .warning }
        return .normal
    }

    var allText: String { lines.map(\.text).joined(separator: "\n") }
}

struct DeviceLogView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(DeviceLogWindow.deviceKey) private var deviceUDID = ""
    @State private var session = DeviceLogSession()
    @State private var filter = ""
    @State private var followsTail = true

    private var connectedDevices: [Device] { model.devices.filter(\.isConnected) }

    private var shownLines: [DeviceLogSession.Line] {
        guard !filter.isEmpty else { return session.lines }
        return session.lines.filter { $0.text.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        content
            .navigationTitle("Cihaz Günlüğü")
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
            .onAppear {
                if !connectedDevices.contains(where: { $0.udid == deviceUDID }) {
                    deviceUDID = connectedDevices.first?.udid ?? ""
                }
                if !deviceUDID.isEmpty { session.start(udid: deviceUDID) }
            }
            .onChange(of: deviceUDID) { _, udid in
                session.clear()
                if !udid.isEmpty { session.start(udid: udid) }
            }
            .onDisappear { session.stop() }
    }

    @ViewBuilder private var content: some View {
        if connectedDevices.isEmpty {
            ContentUnavailableView("Bağlı cihaz yok", systemImage: "iphone.gen3",
                                   description: Text("Günlüğü görmek için bir cihaz bağlayın."))
        } else if let error = session.error, session.lines.isEmpty {
            ContentUnavailableView {
                Label("Günlük açılamadı", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Yeniden Dene") { session.start(udid: deviceUDID) }
            }
        } else if session.lines.isEmpty {
            ContentUnavailableView {
                Label(session.isStarting ? "Bağlanılıyor…" : "Günlük bekleniyor", systemImage: "text.alignleft")
            }
        } else if shownLines.isEmpty {
            ContentUnavailableView.search(text: filter)
        } else {
            logList
        }
    }

    private var logList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(shownLines) { line in
                        Text(verbatim: line.text)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(color(for: line.level))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: session.lines.last?.id) { _, last in
                if followsTail, let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private func color(for level: DeviceLogSession.Level) -> Color {
        switch level {
        case .normal: return .primary
        case .warning: return .orange
        case .error: return .red
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Picker("Cihaz", selection: $deviceUDID) {
                ForEach(connectedDevices) { device in
                    Text(device.name).tag(device.udid)
                }
            }
            .disabled(connectedDevices.isEmpty)
            .help("Günlüğü gösterilen cihaz")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                session.isPaused.toggle()
            } label: {
                Label(session.isPaused ? "Sürdür" : "Duraklat",
                      systemImage: session.isPaused ? "play.fill" : "pause.fill")
            }
            .help(session.isPaused ? "Yeni satırları göstermeye devam et" : "Yeni satırları göstermeyi duraklat")
            .disabled(!session.isRunning)

            Toggle(isOn: $followsTail) {
                Label("Sona Kaydır", systemImage: "arrow.down.to.line")
            }
            .help("Yeni satırlar geldikçe en alta kaydır")

            Button("Temizle", systemImage: "trash") { session.clear() }
                .help("Gösterilen satırları temizle")

            Button("Kaydet…", systemImage: "square.and.arrow.down") { save() }
                .help("Günlüğü bir metin dosyasına kaydet")
                .disabled(session.lines.isEmpty)
        }
        ToolbarItem(placement: .primaryAction) {
            ToolbarSearchField(text: $filter, prompt: String(localized: "Filtrele"))
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if session.isRunning {
                Label(session.isPaused ? "Duraklatıldı" : "Canlı",
                      systemImage: session.isPaused ? "pause.circle" : "dot.radiowaves.left.and.right")
            } else if let error = session.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .help(error)
            }
            Spacer()
            Text(filter.isEmpty
                 ? String(localized: "\(session.lines.count) satır")
                 : String(localized: "\(shownLines.count) / \(session.lines.count) satır"))
            if session.dropped > 0 {
                Text("\(session.dropped) satır atlandı")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText, .log]
        panel.nameFieldStringValue = "device-log.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = filter.isEmpty ? session.allText : shownLines.map(\.text).joined(separator: "\n")
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
