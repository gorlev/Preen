// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A developer team of the signed-in Apple ID.
struct AppleTeam: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var isFree: Bool
}

/// A trusted phone number Apple can text the verification code to. `number`
/// is already masked by Apple (for example "+90 (•••) •••-••-12").
struct AppleSMSNumber: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var number: String
}

enum AppleIDLoginState: Equatable, Sendable {
    case idle
    case loggingIn
    /// A code was sent to the trusted devices (or by SMS after `requestSMS`).
    case needsCode(smsNumbers: [AppleSMSNumber], lastError: String?)
    case loggedIn(email: String, teams: [AppleTeam])
    case failed(AppleIDError)
}

struct AppleIDError: Error, LocalizedError, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Apple turned the sign-in down, for a reason its code does not prove.
        case signInRefused
        /// There is no session, or Apple no longer takes it.
        case signInNeeded
        case wrongPassword, wrongCode, anisette, locked, appIDLimit, appIDMissing, certificateLimit, distributionCertificateLimit, network, other

        init(backend: String?) {
            switch backend {
            case "sessionExpired", "sessionMissing": self = .signInNeeded
            default: self = backend.flatMap(Self.init(rawValue:)) ?? .other
            }
        }
    }

    var kind: Kind
    /// Apple's result code when there is one (for example -20101 or 7460).
    var code: Int?
    /// The backend's or Apple's own message (English).
    var message: String

    static var refusedText: String {
        String(localized: "Apple girişi reddetti. E-posta adresinizi ve parolanızı kontrol edin. Doğruysalar Preen'in bu sürümü eskimiş olabilir; yeni bir sürüm olup olmadığına bakın.")
    }

    /// Apple's own words and code.
    var appleText: String? {
        guard !message.isEmpty else { return code.map { "Apple: \($0)" } }
        return "Apple: \(message)" + (code.map { " (\($0))" } ?? "")
    }

    var errorDescription: String? {
        switch kind {
        case .wrongPassword:
            return String(localized: "Apple ID e-posta adresi veya parola yanlış. Bilgilerinizi kontrol edip yeniden deneyin.")
        case .signInRefused:
            return [Self.refusedText, appleText].compactMap { $0 }.joined(separator: "\n\n")
        case .signInNeeded:
            return String(localized: "Apple ID ile giriş yapmanız gerekiyor.")
        case .wrongCode:
            return String(localized: "Doğrulama kodu yanlış ya da süresi dolmuş. Lütfen size gönderilen son kodu girin.")
        case .anisette:
            return String(localized: "Apple oturum açma isteğini doğrulayamadı (anisette sunucusu yanıt vermedi ya da istek reddedildi). Biraz sonra yeniden deneyin veya başka bir anisette sunucusu seçin.")
        case .locked:
            return String(localized: "Apple ID hesabınız güvenlik nedeniyle kilitlendi. Kilidi iforgot.apple.com adresinden açtıktan sonra yeniden deneyin.")
        case .appIDLimit:
            return String(localized: "Ücretsiz hesaplar 7 gün içinde en fazla 10 App ID oluşturabilir ve bu sınıra ulaşıldı. Birkaç gün sonra yeniden deneyin veya daha önce imzaladığınız bir uygulamayı yeniden imzalayın.")
        case .appIDMissing:
            return String(localized: "Cihazdaki kopyanın App ID'si bu Apple ID'nin takımında kayıtlı değil. Hiçbir şey değiştirilmedi.")
        case .certificateLimit:
            return String(localized: "Bu hesabın geliştirme sertifikası sınırı doldu. Kullanmadığınız bir sertifikayı iptal edip yeniden deneyin.")
        case .distributionCertificateLimit:
            return String(localized: "Apple bu hesap için yeni bir dağıtım sertifikası vermiyor. developer.apple.com adresinde kullanmadığınız bir dağıtım sertifikasını iptal edip yeniden deneyin.")
        case .network:
            return String(localized: "Apple sunucularına ulaşılamadı. İnternet bağlantınızı kontrol edip yeniden deneyin.")
        case .other:
            if code == 1102 {
                return String(localized: "Bu Apple ID ile geliştirici hizmetleri kullanılamıyor; hesap yaş sınırının altında olabilir. Apple'ın mesajı: \(message)")
            }
            if let code {
                return String(localized: "Apple bir hata bildirdi (\(code)): \(message)")
            }
            return String(localized: "İşlem tamamlanamadı: \(message)")
        }
    }
}

struct AppleCertificateInfo: Codable, Hashable, Identifiable, Sendable {
    /// The certificate's serial number.
    var id: String
    var name: String
    var machineName: String?
    var expires: Date?
}

/// Everything needed to sign one app with the free account. The files live in
/// a fresh temporary folder that the caller removes after signing.
struct AppleProvisioning: Sendable {
    var p12URL: URL
    var p12Password: String
    var profileURL: URL
    /// The rewritten identifier to sign with (`<original>.<TEAMID>`).
    /// Extensions keep their suffix after it (`<original>.<TEAMID>.widget`)
    /// and are signed with this same profile, unless they have their own.
    var bundleIdentifier: String
    var expiresAt: Date
    var teamID: String
    /// `group.<bundleIdentifier>`, registered and assigned to the App ID.
    var appGroupIdentifier: String
    /// Serial of the development certificate inside the .p12.
    var certificateSerial: String
    /// Profiles of extensions with an App ID of their own, by bundle id.
    var extensionProfiles: [String: URL] = [:]
    /// Requested entitlements that Apple's profiles do not allow.
    var missingEntitlements: [String] = []
}

/// The profile of one extension, as the backend returns it.
struct ExtensionProfileReply: Decodable, Equatable, Sendable {
    var bundleIdentifier: String
    var profilePath: String
    var applicationIdentifier: String?
    var certificateSerials: [String]
}

struct AppleAccountUsage: Sendable {
    /// App IDs that can still be created now (free accounts: 10 per 7 days).
    var appIDsAvailable: Int?
    var appIDsUsed: Int
    var devices: Int
    var certificates: [AppleCertificateInfo]
    /// The account's App IDs, the one that expires next first.
    var appIDs: [AppleAppID] = []
}

struct AppleAppID: Identifiable, Hashable, Sendable {
    var identifier: String
    var name: String
    /// When a free account's App ID expires and frees its place.
    var expires: Date?

    var id: String { identifier }
}

/// Swift front-end for the Apple ID part of the Rust backend: sign-in with
/// two-factor codes, then device, certificate, App ID and profile handling on
/// Apple's developer portal. Nothing here talks to a device, so none of it
/// takes `DeviceService`'s backend lock.
///
/// The password is passed in for each sign-in and never stored by the
/// backend; only the anisette machine state and the certificate private key
/// are kept, owner-only, in the configured storage directory.
enum AppleIDService {

    /// Anisette servers in the order they are tried.
    static let defaultAnisetteServers: [URL] = [
        URL(string: "https://mac-ani.jkcoxson.com")!,
        URL(string: "https://ani.iloader.app")!,
        URL(string: "https://new.ani.sidestore.io")!,
    ]

    /// Application Support/Preen/AppleID.
    static var defaultStorageDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Preen/AppleID", isDirectory: true)
    }

    private final class Configuration: @unchecked Sendable {
        let lock = NSLock()
        var done = false
    }

    private static let configuration = Configuration()

    /// Sets the storage directory and anisette servers. Call once at launch
    /// (calling again replaces the configuration). An empty list means the
    /// default servers.
    static func configure(storageDirectory: URL, anisetteServers: [URL]) {
        let servers = (anisetteServers.isEmpty ? defaultAnisetteServers : anisetteServers).map(\.absoluteString)
        let json = (try? JSONEncoder().encode(servers)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let path = storageDirectory.path
        configuration.lock.lock()
        defer { configuration.lock.unlock() }
        let response = call { preen_appleid_configure(path, json) }
        configuration.done = response.map { isOK($0) } ?? false
    }

    /// Falls back to the default location and servers if `configure` was
    /// never called.
    private static func ensureConfigured() {
        configuration.lock.lock()
        let done = configuration.done
        configuration.lock.unlock()
        if !done {
            configure(storageDirectory: defaultStorageDirectory, anisetteServers: [])
        }
    }

    /// Starts signing in and returns at once; follow progress with
    /// `loginState()`. Replaces any account that is already signed in.
    static func startLogin(email: String, password: String) throws {
        ensureConfigured()
        try expectOK(call { preen_appleid_login_start(email, password) })
    }

    /// Current sign-in state. Cheap (no network); fine to poll ~4 times a second.
    static func loginState() -> AppleIDLoginState {
        guard let response = call({ preen_appleid_login_status_json() }),
              let data = response.data(using: .utf8),
              let status = try? JSONDecoder().decode(StatusDTO.self, from: data) else {
            return .failed(AppleIDError(kind: .other, code: nil,
                                        message: String(localized: "Apple ID durumu okunamadı.")))
        }
        switch status.state {
        case "loggingIn":
            return .loggingIn
        case "needsCode":
            let numbers = (status.smsNumbers ?? []).map { AppleSMSNumber(id: $0.id, number: $0.number) }
            return .needsCode(smsNumbers: numbers,
                              lastError: codeEntryNote(status.lastError,
                                                           chooseMethod: status.chooseMethod ?? false))
        case "loggedIn":
            let teams = (status.teams ?? []).map { AppleTeam(id: $0.id, name: $0.name, isFree: $0.isFree) }
            return .loggedIn(email: status.email ?? "", teams: teams)
        case "failed":
            return .failed(AppleIDError(kind: AppleIDError.Kind(backend: status.kind),
                                        code: status.code,
                                        message: status.message ?? ""))
        default:
            return .idle
        }
    }

    /// Submits the six-digit verification code.
    static func submitCode(_ code: String) throws {
        let digits = code.filter { !$0.isWhitespace }
        try expectOK(call { preen_appleid_submit_code(digits) })
    }

    /// Asks Apple to send the code by SMS to the trusted number with this id.
    static func requestSMS(numberID: Int) throws {
        guard let id = UInt32(exactly: numberID) else {
            throw AppleIDError(kind: .other, code: nil, message: "unknown trusted phone number")
        }
        try expectOK(call { preen_appleid_request_sms(id) })
    }

    /// Cancels a sign-in in progress or clears a failed one. A signed-in
    /// account stays signed in.
    static func cancelLogin() {
        _ = call { preen_appleid_cancel_login() }
    }

    /// Signs out. The stored anisette state and certificate key are kept so
    /// the next sign-in on this Mac reuses the same certificate.
    static func logout() {
        _ = call { preen_appleid_logout() }
    }

    /// Writes the signed-in account's session, without the password, into
    /// `folder` for Preen on the iPhone. Throws when there is no session.
    static func exportSession(to folder: URL) throws {
        ensureConfigured()
        try expectOK(call { preen_appleid_export_session(folder.path) })
    }

    /// Blocking (call off the main actor). Registers the device, ensures the
    /// certificate and App ID (+ app group), downloads the profile, writes the
    /// .p12 and .mobileprovision into a fresh temp folder. A paid team also
    /// gets the `capabilities` turned on.
    static func provision(teamID: String, deviceUDID: String, deviceName: String, deviceKind: Device.Kind,
                          bundleIdentifier: String, existingAppID: String? = nil,
                          appName: String, capabilities: [BundleCapabilities] = []) throws -> AppleProvisioning {
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory
            .appendingPathComponent("Preen-AppleID-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        } catch {
            throw AppleIDError(kind: .other, code: nil, message: error.localizedDescription)
        }
        let output = folder.path
        let kind = deviceKind.rawValue
        do {
            let response = call {
                preen_appleid_provision(teamID, deviceUDID, deviceName, kind, bundleIdentifier,
                                        existingAppID ?? "", appName, json(capabilities), output)
            }
            let dto: ProvisionDTO = try decode(response)
            return AppleProvisioning(p12URL: URL(fileURLWithPath: dto.p12Path),
                                     p12Password: dto.p12Password,
                                     profileURL: URL(fileURLWithPath: dto.profilePath),
                                     bundleIdentifier: dto.bundleIdentifier,
                                     expiresAt: Date(timeIntervalSince1970: dto.expiresAt),
                                     teamID: dto.teamID,
                                     appGroupIdentifier: dto.appGroupIdentifier,
                                     certificateSerial: dto.certificateSerial,
                                     extensionProfiles: Dictionary(uniqueKeysWithValues: dto.extensions.map {
                                         ($0.bundleIdentifier, URL(fileURLWithPath: $0.profilePath))
                                     }),
                                     missingEntitlements: dto.missingEntitlements)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
    }

    /// Blocking. App ID allowance, registered devices and development
    /// certificates of the team.
    static func usage(teamID: String) throws -> AppleAccountUsage {
        let dto: UsageDTO = try decode(call { preen_appleid_usage_json(teamID) })
        return AppleAccountUsage(
            appIDsAvailable: dto.appIDsAvailable,
            appIDsUsed: dto.appIDsUsed,
            devices: dto.devices,
            certificates: dto.certificates.map {
                AppleCertificateInfo(id: $0.serial, name: $0.name, machineName: $0.machineName,
                                     expires: $0.expires.map(Date.init(timeIntervalSince1970:)))
            },
            appIDs: (dto.appIDs ?? []).map {
                AppleAppID(identifier: $0.identifier, name: $0.name,
                           expires: $0.expires.map(Date.init(timeIntervalSince1970:)))
            })
    }

    /// Blocking. Revokes a development certificate (apps signed with it stop
    /// launching).
    static func revokeCertificate(teamID: String, serial: String) throws {
        try expectOK(call { preen_appleid_revoke_certificate(teamID, serial) })
    }

    /// `capabilities` the way the backend reads them.
    static func json(_ capabilities: [BundleCapabilities]) -> String {
        guard !capabilities.isEmpty, let data = try? JSONEncoder().encode(capabilities) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Plumbing

    private struct StatusDTO: Decodable {
        struct Number: Decodable { var id: Int; var number: String }
        struct Team: Decodable { var id: String; var name: String; var isFree: Bool }
        var state: String
        var smsNumbers: [Number]?
        var lastError: String?
        var chooseMethod: Bool?
        var email: String?
        var teams: [Team]?
        var kind: String?
        var code: Int?
        var message: String?
    }

    private struct ErrorDTO: Decodable {
        var error: String
        var kind: String?
        var code: Int?
    }

    private struct ProvisionDTO: Decodable {
        var p12Path: String
        var p12Password: String
        var profilePath: String
        var bundleIdentifier: String
        var appGroupIdentifier: String
        var expiresAt: Double
        var teamID: String
        var certificateSerial: String
        var extensions: [ExtensionProfileReply]
        var missingEntitlements: [String]
    }

    private struct UsageDTO: Decodable {
        struct Certificate: Decodable {
            var serial: String
            var name: String
            var machineName: String?
            var expires: Double?
        }
        struct AppID: Decodable {
            var identifier: String
            var name: String
            var expires: Double?
        }
        var appIDsAvailable: Int?
        var appIDsUsed: Int
        var devices: Int
        var certificates: [Certificate]
        var appIDs: [AppID]?
    }

    /// The note shown with the code field: Apple's "incorrect code" becomes the Turkish
    /// explanation; a refused method asks the user to pick an SMS number.
    private static func codeEntryNote(_ raw: String?, chooseMethod: Bool) -> String? {
        if let raw, raw.contains("-21669") {
            return AppleIDError(kind: .wrongCode, code: -21669, message: raw).errorDescription
        }
        if chooseMethod {
            let hint = String(localized: "Kodu SMS ile almak için bir telefon numarası seçin.")
            return raw.map { "\($0)\n\(hint)" } ?? hint
        }
        return raw
    }

    private static func call(_ ffi: () -> UnsafeMutablePointer<CChar>?) -> String? {
        guard let raw = ffi() else { return nil }
        defer { preen_string_free(raw) }
        return String(cString: raw)
    }

    private static func isOK(_ response: String) -> Bool {
        response.contains("\"ok\":true")
    }

    private static func backendError(_ response: String?) -> AppleIDError {
        guard let response else {
            return AppleIDError(kind: .other, code: nil,
                                message: String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        if let data = response.data(using: .utf8),
           let dto = try? JSONDecoder().decode(ErrorDTO.self, from: data) {
            return AppleIDError(kind: AppleIDError.Kind(backend: dto.kind),
                                code: dto.code, message: dto.error)
        }
        return AppleIDError(kind: .other, code: nil, message: response)
    }

    private static func expectOK(_ response: String?) throws {
        guard let response, isOK(response) else { throw backendError(response) }
    }

    private static func decode<T: Decodable>(_ response: String?) throws -> T {
        guard let response, let data = response.data(using: .utf8),
              (try? JSONDecoder().decode(ErrorDTO.self, from: data)) == nil else {
            throw backendError(response)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw AppleIDError(kind: .other, code: nil,
                               message: String(localized: "Apple ID yanıtı okunamadı."))
        }
    }
}
