// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import OSLog

/// Forwards the device library's log lines to the system log (Console, and
/// Help > Export Diagnostics).
enum BackendLog {
    private static let log = Logger(subsystem: "com.preen.Preen", category: "Backend")

    /// Call once at launch.
    static func start() {
        preen_set_log_handler { message in
            guard let message else { return }
            let line = Redactor.redact(String(cString: message))
            BackendLog.log.notice("\(line, privacy: .public)")
        }
    }
}

enum DeviceServiceError: LocalizedError {
    case backend(String)

    var errorDescription: String? {
        switch self {
        case .backend where isPairingRejected:
            return String(localized: "Cihaz bu Mac'in eşleştirmesini artık tanımıyor. Cihazlar'da Cihaz Ekle… ile yeniden eşleştirin.")
        case .backend(let m): return m
        }
    }

    /// It answered, but forgot this Mac.
    var isPairingRejected: Bool {
        switch self {
        case .backend(let message): message.contains("Pair verify failed")
        }
    }
}

struct AppleTVPairingCandidate: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
}

struct AppleTVPairingStatus: Decodable {
    let state: String
    let name: String?
    let udid: String?
    let message: String?
    /// The six-digit code to type on an iPhone or iPad during wireless pairing.
    let code: String?
}

/// One poll of the live device log. `dropped` counts records the backend
/// discarded since the previous read because its buffer was full.
struct SyslogBatch: Sendable {
    var lines: [String]
    var dropped: Int
    var isRunning: Bool
    var error: String?
}

/// Swift front-end for the Rust `idevice` backend (via the C FFI): enumerate
/// connected devices and install a signed .ipa.
enum DeviceService {

    /// Serializes the calls that talk to usbmuxd or a device (list, install,
    /// Wi-Fi, discovery). The Apple TV pairing status, PIN and cancel calls only
    /// touch the backend's mutex-guarded pairing state, so they skip this lock;
    /// otherwise a long install would freeze the pairing sheet.
    private static let ffiLock = NSLock()

    private static func withBackend<T>(_ body: () -> T) -> T {
        ffiLock.lock()
        defer { ffiLock.unlock() }
        return body()
    }

    private struct DeviceDTO: Decodable {
        var udid: String
        var connection: String
        /// False for a paired Apple TV that did not answer on the network
        /// lately. Missing in older payloads, which only listed live devices.
        var connected: Bool?
        /// True for an iPhone or iPad found over Wi-Fi that only installs and
        /// lists apps once it is paired with Preen (iOS 26.4 and later).
        var needsPairing: Bool?
        var name: String
        var productType: String
        var productVersion: String
    }

    private static var remotePairingDirectory: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first!
        return base.appendingPathComponent("Preen/RemotePairing", isDirectory: true).path
    }

    /// Runs an FFI call under the serialization lock and returns its (freed) string.
    static func callBackend(_ ffi: () -> UnsafeMutablePointer<CChar>?) -> String? {
        withBackend {
            guard let raw = ffi() else { return nil }
            defer { preen_string_free(raw) }
            return String(cString: raw)
        }
    }

    /// Runs an FFI call that is safe to run concurrently with others.
    static func callUnlocked(_ ffi: () -> UnsafeMutablePointer<CChar>?) -> String? {
        guard let raw = ffi() else { return nil }
        defer { preen_string_free(raw) }
        return String(cString: raw)
    }

    /// Enumerates connected USB/network devices. Blocking; call off the main actor.
    static func listDevices() -> [Device] {
        configureRemotePairingStorage()
        guard let json = callBackend({ preen_idevice_list_json() }),
              let data = json.data(using: .utf8),
              let dtos = try? JSONDecoder().decode([DeviceDTO].self, from: data) else {
            return []  // an {"error":...} object or malformed payload -> no devices
        }
        // Drop Bonjour-only phantom entries: usbmuxd advertises networked devices
        // with a MAC-derived pseudo-UDID (contains ':') that can't be installed
        // to. Real Apple UDIDs never contain a colon.
        let real = dtos.map(map).filter { !$0.udid.contains(":") }
        // Collapse duplicates by UDID, preferring the USB entry.
        var seen = Set<String>()
        var result: [Device] = []
        let usbFirst = real.sorted { ($0.connection == .usb ? 0 : 1) < ($1.connection == .usb ? 0 : 1) }
        for device in usbFirst where seen.insert(device.udid).inserted {
            result.append(device)
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Finds Apple TVs that currently have Settings > Remotes and Devices >
    /// Remote App and Devices open. Blocking; call off the main actor.
    static func discoverAppleTVs() throws -> [AppleTVPairingCandidate] {
        configureRemotePairingStorage()
        guard let response = callBackend({ preen_idevice_discover_apple_tvs_json() }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if let message = errorMessage(from: response) {
            throw DeviceServiceError.backend(message)
        }
        guard let data = response.data(using: .utf8),
              let devices = try? JSONDecoder().decode([AppleTVPairingCandidate].self, from: data) else {
            throw DeviceServiceError.backend(String(localized: "Apple TV arama yanıtı okunamadı."))
        }
        return devices
    }

    /// Opens the RemotePairing connection first. tvOS displays its PIN only
    /// after the backend reaches the awaitingPin protocol state.
    static func startAppleTVPairing(candidateID: String) throws {
        configureRemotePairingStorage()
        guard let response = callBackend({ preen_idevice_start_apple_tv_pairing(candidateID) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Apple TV eşleştirilemedi."))
    }

    /// Makes this Mac show up on iPhones and iPads (iOS 27 and later) under
    /// Settings › Privacy & Security › Developer Mode › Devices. Progress comes
    /// from `appleTVPairingStatus()`, which serves both kinds of pairing.
    static func startDevicePairing() throws {
        configureRemotePairingStorage()
        guard let response = callBackend({ preen_idevice_start_device_pairing("Preen") }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Cihaz eşleştirilemedi."))
    }

    static func appleTVPairingStatus() throws -> AppleTVPairingStatus {
        guard let response = callUnlocked({ preen_idevice_apple_tv_pairing_status_json() }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if let message = errorMessage(from: response) {
            throw DeviceServiceError.backend(message)
        }
        guard let data = response.data(using: .utf8),
              let status = try? JSONDecoder().decode(AppleTVPairingStatus.self, from: data) else {
            throw DeviceServiceError.backend(String(localized: "Apple TV eşleştirme durumu okunamadı."))
        }
        return status
    }

    static func submitAppleTVPairingPIN(_ pin: String) throws {
        guard let response = callUnlocked({ preen_idevice_submit_apple_tv_pairing_pin(pin) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Apple TV eşleştirilemedi."))
    }

    static func cancelAppleTVPairing() {
        _ = callUnlocked { preen_idevice_cancel_apple_tv_pairing() }
    }

    /// Enables Wi-Fi visibility for a USB-connected device. Blocking; call off main.
    static func enableWifi(udid: String) throws {
        guard let response = callBackend({ preen_idevice_enable_wifi(udid) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Wi-Fi bağlantısı etkinleştirilemedi."))
    }

    /// Uninstalls an app by bundle id. Blocking; call off the main actor.
    static func uninstall(udid: String, bundleId: String) throws {
        guard let response = callBackend({ preen_idevice_uninstall(udid, bundleId) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response) ?? String(localized: "Kaldırma başarısız oldu."))
    }

    /// Lists the user-installed apps on the device. Takes ffiLock like install
    /// and uninstall, so a listing never runs against an app being replaced.
    /// Blocking; call off the main actor.
    static func installedApps(udid: String) throws -> [DeviceApp] {
        guard let response = callBackend({ preen_idevice_installed_apps_json(udid) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if let message = errorMessage(from: response) {
            throw DeviceServiceError.backend(message)
        }
        guard let data = response.data(using: .utf8),
              let apps = try? JSONDecoder().decode([DeviceApp].self, from: data) else {
            throw DeviceServiceError.backend(String(localized: "Uygulama listesi okunamadı."))
        }
        return apps
    }

    /// Installs the signed .ipa onto the device. Blocking; call off the main actor.
    static func install(udid: String, ipaPath: String) throws {
        guard let response = callBackend({ preen_idevice_install(udid, ipaPath) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Kurulum başarısız oldu."))
    }

    // MARK: - App data

    struct AppDataResult: Decodable, Sendable {
        /// "container" for everything, "documents" for the Documents folder.
        var scope: String
        var bytes: Int64
    }

    private struct AppDataProgressDTO: Decodable {
        var phase: String
        var bytes: Int64
        var totalBytes: Int64
    }

    /// Copies an app's data into `folder`, which must be empty. Takes ffiLock,
    /// so the app is not replaced meanwhile. Blocking; call off the main actor.
    static func exportAppData(udid: String, bundleId: String, to folder: URL) throws -> AppDataResult {
        configureRemotePairingStorage()
        guard let response = callBackend({ preen_idevice_app_data_export(udid, bundleId, folder.path) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if let message = errorMessage(from: response) { throw DeviceServiceError.backend(message) }
        guard let result = try? JSONDecoder().decode(AppDataResult.self, from: Data(response.utf8)) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        return result
    }

    /// Writes data saved by `exportAppData` over the app's current files.
    static func restoreAppData(udid: String, bundleId: String, from folder: URL) throws {
        configureRemotePairingStorage()
        guard let response = callBackend({ preen_idevice_app_data_restore(udid, bundleId, folder.path) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Cihaz backend'i yanıt vermedi."))
    }

    /// How far the running call is (0...1), or nil when none runs.
    static func appDataProgress() -> Double? {
        guard let response = callUnlocked({ preen_idevice_app_data_status_json() }),
              let status = try? JSONDecoder().decode(AppDataProgressDTO.self, from: Data(response.utf8)),
              status.phase != "idle", status.totalBytes > 0 else { return nil }
        return min(1, Double(status.bytes) / Double(status.totalBytes))
    }

    static func cancelAppData() {
        _ = callUnlocked { preen_idevice_app_data_cancel() }
    }

    // MARK: - JIT
    //
    // Like the log calls, these skip ffiLock: opening an app with JIT can stay
    // attached for minutes, and it opens its own tunnel to the device.

    private struct JITProgressDTO: Decodable {
        var stage: JITStage
    }

    /// Launches the app on the device and lets it use JIT. Blocks until the
    /// app runs on its own, which can take minutes on devices where the app
    /// has to ask for its executable memory; call off the main actor.
    static func enableJIT(udid: String, bundleId: String) throws -> JITResult {
        // An empty folder means the one Xcode installs the disk images in.
        guard let response = callUnlocked({ preen_idevice_enable_jit(udid, bundleId, "") }) else {
            throw JITFailure(kind: .other, detail: String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if let failure = JITFailure(response: response) { throw failure }
        guard let data = response.data(using: .utf8),
              let result = try? JSONDecoder().decode(JITResult.self, from: data) else {
            throw JITFailure(kind: .other, detail: String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        return result
    }

    /// How far the running `enableJIT` call is. Non-blocking.
    static func jitStage() -> JITStage {
        guard let response = callUnlocked({ preen_idevice_jit_status_json() }),
              let data = response.data(using: .utf8),
              let progress = try? JSONDecoder().decode(JITProgressDTO.self, from: data) else {
            return .idle
        }
        return progress.stage
    }

    /// Ends the running `enableJIT` call; the app keeps running. Non-blocking.
    static func cancelJIT() {
        _ = callUnlocked { preen_idevice_cancel_jit() }
    }

    // MARK: - Live syslog
    //
    // None of these take ffiLock. usbmuxd serves each client socket
    // independently and lockdown allows concurrent service sessions, so the
    // log connection can open while an install holds the lock; an Apple TV
    // log session opens its own RemotePairing tunnel, as every Apple TV call
    // does. Read and stop only touch the backend's mutex-guarded log buffer.

    private struct SyslogDTO: Decodable {
        var lines: [String]
        var dropped: Int
        var running: Bool
        var error: String?
    }

    /// Starts streaming the device log, replacing any running session. Blocks
    /// until the connection is up (up to about a minute); call off the main actor.
    static func startSyslog(udid: String) throws {
        // Remote pairing storage is configured by listDevices (it takes
        // ffiLock), and a device has to be listed before it can be chosen.
        guard let response = callUnlocked({ preen_idevice_syslog_start(udid) }) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Cihaz günlüğü başlatılamadı."))
    }

    /// Returns and removes up to `maxLines` buffered log lines. Non-blocking;
    /// safe to call from any thread, including the main actor.
    static func readSyslog(maxLines: Int = 2000) -> SyslogBatch {
        let limit = UInt32(clamping: max(0, maxLines))
        guard let response = callUnlocked({ preen_idevice_syslog_read(limit) }),
              let data = response.data(using: .utf8) else {
            return SyslogBatch(lines: [], dropped: 0, isRunning: false,
                               error: String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if let dto = try? JSONDecoder().decode(SyslogDTO.self, from: data) {
            return SyslogBatch(lines: dto.lines, dropped: dto.dropped,
                               isRunning: dto.running, error: dto.error)
        }
        return SyslogBatch(lines: [], dropped: 0, isRunning: false,
                           error: errorMessage(from: response)
                               ?? String(localized: "Cihaz günlüğü okunamadı."))
    }

    /// Stops the log session. Lines already buffered stay readable until the
    /// next start. Non-blocking; safe to call repeatedly.
    static func stopSyslog() {
        _ = callUnlocked { preen_idevice_syslog_stop() }
    }

    private static func map(_ dto: DeviceDTO) -> Device {
        let kind: Device.Kind
        if dto.productType.hasPrefix("iPad") { kind = .ipad }
        else if dto.productType.hasPrefix("AppleTV") { kind = .appletv }
        else { kind = .iphone }

        return Device(
            name: dto.name,
            kind: kind,
            osVersion: dto.productVersion,
            udid: dto.udid,
            connection: dto.connection == "usb" ? .usb : .wireless,
            isPaired: !(dto.needsPairing ?? false),
            isConnected: dto.connected ?? true
        )
    }

    private static func configureRemotePairingStorage() {
        let path = remotePairingDirectory
        _ = callBackend { preen_idevice_configure_remote_storage(path) }
    }

    static func errorMessage(from response: String) -> String? {
        guard let data = response.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj["error"] as? String
    }
}
