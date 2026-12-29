// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum PhoneClientError: LocalizedError, Equatable {
    /// The phone was never connected to this Mac by cable.
    case noPairingRecord
    case transferFailed(String)
    case notBundled
    /// The phone has a later Preen than this Mac, and that one could not be
    /// downloaded.
    case publishedUnavailable

    init(backend message: String) {
        self = message.hasPrefix("no pairing record") ? .noPairingRecord : .transferFailed(message)
    }

    var errorDescription: String? {
        switch self {
        case .noPairingRecord:
            return String(localized: "Bu Mac'in iPhone ile eşleştirme kaydı yok. iPhone'u bir kez kabloyla bağlayın, “Bu bilgisayara güvenilsin mi?” sorulunca Güven'e dokunun ve yeniden eşitleyin.")
        case .transferFailed(let detail):
            return String(localized: "Bilgiler iPhone'a aktarılamadı. iPhone'un kilidini açıp yeniden eşitleyin. Ayrıntı: \(detail)")
        case .notBundled:
            return String(localized: "Preen'in bu kopyası iPhone uygulamasını içermiyor.")
        case .publishedUnavailable:
            return String(localized: "iPhone'daki Preen bu Mac'tekinden daha yeni ve o sürüm indirilemedi. İnternet bağlantınızı denetleyip yeniden deneyin ya da Mac'teki Preen'i güncelleyin.")
        }
    }
}

/// Copies what Preen on the iPhone needs into its container and reads back
/// what it renewed (see PhoneTransfer). Blocking; call off the main actor.
enum PhoneClientService {

    /// The unsigned app for the phone, when this build contains it
    /// (scripts/build-mobile.sh).
    static let bundledIPA: URL? = Bundle.main.url(forResource: "PreenMobile", withExtension: "ipa")

    /// Downloads the newest published phone app, unless that is older than
    /// `installed`, and hands it to `body`. The file is deleted afterwards.
    static func withPublishedIPA<T>(from installed: String, body: (URL) async throws -> T) async throws -> T {
        guard case .newest(let app?) = await PhoneAppFeed.fetch(), !AppModel.isNewer(installed, than: app.release.version),
              let (download, response) = try? await URLSession.shared.download(from: app.downloadURL) else {
            throw PhoneClientError.publishedUnavailable
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Preen-\(UUID().uuidString).ipa")
        defer {
            try? FileManager.default.removeItem(at: download)
            try? FileManager.default.removeItem(at: file)
        }
        let isGenuine = await Task.detached(priority: .userInitiated) {
            guard (response as? HTTPURLResponse)?.statusCode == 200, PhoneAppFeed.isSigned(download, by: app.signature),
                  (try? FileManager.default.moveItem(at: download, to: file)) != nil,
                  let found = try? IPAInspector.inspect(file) else { return false }
            // An older file has a valid signature too.
            return found.bundleIdentifier == PhoneTransfer.phoneBundleIdentifier
                && PhoneAppRelease(version: found.version, build: found.buildVersion ?? "") == app.release
        }.value
        guard isGenuine else { throw PhoneClientError.publishedUnavailable }
        return try await body(file)
    }

    /// Whether the phone has to be connected by cable once, because this Mac
    /// has no pairing record to send. Any other failure is left to the
    /// transfer, which may still succeed. Blocking.
    static func needsCable(udid: String) -> Bool {
        needsCable(response: DeviceService.callUnlocked { preen_phone_check_pairing(udid) })
    }

    static func needsCable(response: String?) -> Bool {
        response.flatMap(DeviceService.errorMessage(from:)).map(PhoneClientError.init(backend:)) == .noPairingRecord
    }

    private static let folderPrefix = "Preen-Phone-"

    /// Sends `transfer` to the phone app `bundleID`. The Apple ID session goes
    /// with it when there is one.
    static func push(_ transfer: PhoneTransfer, to bundleID: String) throws {
        try withTransferFolder(for: transfer, exportSession: AppleIDService.exportSession(to:)) { folder in
            let response = DeviceService.callBackend {
                preen_phone_push(transfer.deviceUDID, bundleID, folder.path,
                                 PhoneTransfer.containerPath, PhoneTransfer.fileName)
            }
            try check(response)
        }
    }

    /// What the phone renewed, or nil when it has not written anything yet.
    static func pull(udid: String, bundleID: String) throws -> PhoneState? {
        try withPrivateFolder { folder in
            let output = folder.appendingPathComponent("phone-state.json")
            let response = DeviceService.callBackend {
                preen_phone_pull(udid, bundleID, PhoneState.containerPath, output.path)
            }
            try check(response)
            guard let data = try? Data(contentsOf: output) else { return nil }
            return try PhoneTransferCoding.decode(PhoneState.self, from: data)
        }
    }

    /// Writes the files of `transfer` into a temporary folder for `body`. The
    /// folder holds a session, so it is deleted whatever happens.
    static func withTransferFolder(for transfer: PhoneTransfer, exportSession: (URL) throws -> Void,
                                   body: (URL) throws -> Void) throws {
        try withPrivateFolder { folder in
            var transfer = transfer
            if transfer.account != nil {
                let session = folder.appendingPathComponent(PhoneTransfer.appleIDFolderName, isDirectory: true)
                do {
                    try exportSession(session)
                    transfer.account?.hasSession = true
                } catch {
                    // The phone asks for the password instead. Nothing half
                    // written may look like a session.
                    try? FileManager.default.removeItem(at: session)
                    transfer.account?.hasSession = false
                }
            }
            let file = folder.appendingPathComponent(PhoneTransfer.fileName)
            guard FileManager.default.createFile(atPath: file.path,
                                                 contents: try PhoneTransferCoding.encode(transfer),
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try body(folder)
        }
    }

    /// Deletes folders that a crash in the middle of a transfer left behind.
    static func removeLeftovers() {
        let temporary = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        for name in names where name.hasPrefix(folderPrefix) {
            try? FileManager.default.removeItem(at: temporary.appendingPathComponent(name))
        }
    }

    private static func withPrivateFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    private static func check(_ response: String?) throws {
        guard let response else {
            throw PhoneClientError.transferFailed(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if let message = DeviceService.errorMessage(from: response) { throw PhoneClientError(backend: message) }
    }
}
