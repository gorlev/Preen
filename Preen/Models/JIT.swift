// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How far opening an app with JIT has come (the device backend's stages).
enum JITStage: String, Decodable, Sendable {
    case idle, connecting, mounting, launching, attaching, waiting

    var label: String {
        switch self {
        case .idle, .connecting: return String(localized: "Cihaza bağlanılıyor…")
        case .mounting: return String(localized: "Geliştirici disk görüntüsü bağlanıyor…")
        case .launching: return String(localized: "Uygulama açılıyor…")
        case .attaching: return String(localized: "Hata ayıklayıcı bağlanıyor…")
        case .waiting: return String(localized: "JIT bekleniyor: uygulamada oyunu ya da sanal makineyi başlatın")
        }
    }
}

/// The app being opened with JIT; one at a time (DeviceApps.swift).
struct JITSession: Equatable, Sendable {
    var udid: String
    var bundleIdentifier: String
    var stage: JITStage = .connecting
}

/// What the device backend reports once the app runs on its own.
struct JITResult: Decodable, Equatable, Sendable {
    enum Outcome: String, Decodable, Sendable {
        /// The debugger attached and left; the app has what it needs.
        case detached
        /// The app never asked for executable memory while the debugger waited.
        case unanswered
        case cancelled
        /// The app quit while the debugger was attached.
        case exited
    }

    var pid: Int
    /// True on devices where attaching a debugger is not enough: the app has
    /// to ask the debugger for each executable region (chips with a Trusted
    /// Execution Monitor, from iOS 26).
    var needsAppSupport: Bool
    var requests: Int
    var outcome: Outcome
}

/// Why an app could not be opened with JIT.
struct JITFailure: Error, Equatable, Sendable {
    enum Kind: String, Sendable {
        case imageMissing, developerModeOff, deviceLocked, notDebuggable, appMissing
        case unsupportedSystem, launchTimeout, network, busy, cancelled, other
    }

    var kind: Kind
    /// The backend's own description, shown when no better one exists.
    var detail: String

    /// Reads the backend's `{"error":…,"kind":…}` answer.
    init?(response: String) {
        guard let data = response.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let detail = object["error"] as? String else { return nil }
        self.kind = (object["kind"] as? String).flatMap(Kind.init(rawValue:)) ?? .other
        self.detail = detail
    }

    init(kind: Kind, detail: String) {
        self.kind = kind
        self.detail = detail
    }

    var message: String {
        switch kind {
        case .imageMissing:
            return String(localized: "Geliştirici disk görüntüsü bulunamadı. Xcode'u kurup bir kez açın; Preen görüntüyü Xcode'un kurduğu yerden alır.")
        case .developerModeOff:
            return String(localized: "Cihazda Geliştirici Modu kapalı. Ayarlar › Gizlilik ve Güvenlik › Geliştirici Modu bölümünden açın.")
        case .deviceLocked:
            return String(localized: "Cihaz kilitli. Kilidini açıp yeniden deneyin.")
        case .launchTimeout:
            return String(localized: "Uygulama zamanında açılmadı. Cihazın kilidini açıp yeniden deneyin.")
        case .notDebuggable:
            return String(localized: "Bu uygulama geliştirme için imzalanmamış (get-task-allow yetkisi yok). JIT yalnızca Apple ID ile veya bir geliştirme sertifikasıyla imzalanan uygulamalarda kullanılabilir.")
        case .appMissing:
            return String(localized: "Uygulama cihazda bulunamadı. Uygulamaları yeniden listeleyin.")
        case .unsupportedSystem:
            return String(localized: "JIT ile açmak için iOS, iPadOS veya tvOS 17.4 ya da sonrası gerekir.")
        case .network:
            return String(localized: "Geliştirici disk görüntüsü Apple'ın sunucusunda imzalanamadı. İnternet bağlantınızı denetleyin.")
        case .busy:
            return String(localized: "Başka bir uygulama JIT ile açılıyor. Bitmesini bekleyin veya durdurun.")
        case .cancelled, .other:
            return detail
        }
    }
}

/// What to tell the user after opening an app with JIT.
struct JITReport: Equatable, Identifiable {
    var title: String
    var message: String
    var id: String { title + message }

    /// The report for a finished attempt, or nil when there is nothing to
    /// say (the user stopped it).
    static func make(appName: String, result: Result<JITResult, JITFailure>) -> JITReport? {
        switch result {
        case .failure(let failure):
            if failure.kind == .cancelled { return nil }
            return JITReport(title: String(localized: "JIT etkinleştirilemedi"), message: failure.message)
        case .success(let result):
            switch result.outcome {
            case .cancelled:
                return nil
            case .detached:
                return JITReport(title: String(localized: "JIT etkin"),
                                 message: String(localized: "“\(appName)” JIT ile açıldı."))
            case .unanswered:
                return JITReport(
                    title: String(localized: "JIT etkinleştirilemedi"),
                    message: String(localized: "“\(appName)” açıldı, ancak JIT için istekte bulunmadı. Bu cihazda (A15, M2 veya daha yeni bir çip; iOS 26 ve sonrası) JIT yalnızca bunu destekleyen uygulamalarda çalışır."))
            case .exited:
                return JITReport(title: String(localized: "JIT etkinleştirilemedi"),
                                 message: String(localized: "“\(appName)” JIT hazırlanırken kapandı."))
            }
        }
    }
}
