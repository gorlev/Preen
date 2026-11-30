// SPDX-License-Identifier: GPL-3.0-or-later
import AppIntents
import Foundation

/// Why a Shortcuts action could not do its work. Shortcuts shows the message
/// as it is, so each one says what to do next.
enum PreenIntentError: Error, CustomLocalizedStringResourceConvertible {
    case unreadableFile
    case importFailed(String)
    case noConnectedDevice
    case deviceNotConnected(String)
    case noCompatibleDevice(AppPlatform)
    case incompatibleDevice(String)
    case notSignedIn
    case noSigningMethod
    case noCertificate(String)
    case jobFailed(String)
    case jobCancelled
    case updatesDisabled
    case autoRefreshDisabled

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unreadableFile:
            return "IPA dosyası okunamadı."
        case .importFailed(let reason):
            return "IPA içe aktarılamadı: \(reason)"
        case .noConnectedDevice:
            return "Bağlı cihaz yok. iPhone, iPad veya Apple TV'nizi bağlayıp yeniden deneyin."
        case .deviceNotConnected(let name):
            return "\(name) bağlı değil. Cihazı bağlayıp yeniden deneyin."
        case .noCompatibleDevice(let platform):
            return platform == .tvos
                ? "Bu bir tvOS uygulaması; kurmak için bir Apple TV eşleştirin."
                : "Bu bir iOS uygulaması; kurmak için bir iPhone veya iPad bağlayın."
        case .incompatibleDevice(let reason):
            return "\(reason)"
        case .notSignedIn:
            return "Apple ID ile giriş yapılmamış. Preen'de Apple ID ile giriş yapıp yeniden deneyin."
        case .noSigningMethod:
            return "İmzalama yöntemi yok. Preen'de Apple ID ile giriş yapın veya bir sertifika içe aktarın."
        case .noCertificate(let osName):
            return "Bu cihaz için \(osName) profili içeren bir sertifika gerekir."
        case .jobFailed(let reason):
            return "\(reason)"
        case .jobCancelled:
            return "Kurulum iptal edildi."
        case .updatesDisabled:
            return "Güncelleme denetimi Ayarlar'da kapalı."
        case .autoRefreshDisabled:
            return "Otomatik yenileme Ayarlar'da kapalı."
        }
    }
}

extension AppModel {
    /// Devices are normally found by the main window when it opens. A
    /// Shortcuts action can run before that (or with the window closed), so
    /// it scans once itself when nothing is known yet.
    func devicesForIntents() async -> [Device] {
        if devices.isEmpty { await refreshDevices(showIndicator: false) }
        return devices.filter(\.isConnected)
    }
}
