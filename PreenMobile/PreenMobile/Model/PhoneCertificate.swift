// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A certificate of the user's own (.p12) with one of its profiles. The files
/// and the password are in `CertificateStore`.
struct PhoneCertificate: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// The profile's name, which the Mac shows too.
    var name: String
    var commonName: String
    var teamName: String?
    /// Uppercase hex without leading zeros.
    var serial: String
    /// What apps signed with the profile get: `<team>.<App ID>`, where the App
    /// ID may end in `*`.
    var applicationIdentifier: String
    var profileExpiresAt: Date
    var certificateExpiresAt: Date
    /// Profiles for extensions with an App ID of their own. Nil in
    /// certificates added with an earlier Preen.
    var extraProfiles: [ExtraProfile]?
    /// The devices a tvOS profile lists; nil when it allows all of them, and for
    /// profiles of this phone.
    var appleTVs: [String]?

    /// When apps signed with it stop opening.
    var expiresAt: Date { min(profileExpiresAt, certificateExpiresAt) }
    var teamID: String { applicationIdentifier.split(separator: ".").first.map(String.init) ?? "" }
    var appID: String { String(applicationIdentifier.dropFirst(teamID.count + 1)) }
    var isWildcard: Bool { appID.hasSuffix("*") }

    func isExpired(at now: Date) -> Bool { expiresAt <= now }

    /// Whether apps with this bundle id may keep it.
    func covers(_ bundleIdentifier: String) -> Bool {
        isWildcard ? bundleIdentifier.hasPrefix(appID.dropLast()) : bundleIdentifier == appID
    }

    func allows(appleTV id: AppleTV.ID?) -> Bool {
        guard let appleTVs else { return true }
        return appleTVs.contains { $0.caseInsensitiveCompare(id ?? "") == .orderedSame }
    }

    /// Whether an installed app carries this certificate and App ID, so that
    /// this profile alone lets it open.
    func signed(_ app: ManagedApp) -> Bool {
        app.record.mode == .certificate && app.applicationIdentifier == applicationIdentifier
            && app.record.certificateSerial.map(RenewalRules.normalized) == serial
    }

    /// Until when an app signed like this one could open with the profiles
    /// stored here. Nil when one that an extension needs is missing.
    func expiry(for record: InstallRecord) -> Date? {
        let needed = Set((record.extensionIdentifiers ?? [:]).values)
        let extras = (extraProfiles ?? []).filter { needed.contains($0.applicationIdentifier) }
        guard extras.count == needed.count else { return nil }
        return ([expiresAt] + extras.map(\.expiresAt)).min()
    }

    /// Whether the extra profile for the same App ID lasts longer than `new`.
    func hasLater(than new: ExtraProfile) -> Bool {
        (extraProfiles ?? []).contains { $0.applicationIdentifier == new.applicationIdentifier && $0.expiresAt > new.expiresAt }
    }

    func keepingExtras(of old: PhoneCertificate?) -> PhoneCertificate {
        var copy = self
        copy.extraProfiles = old?.extraProfiles
        return copy
    }

    /// The same certificate for the same App ID: the later one replaces the other.
    func isSame(as other: PhoneCertificate) -> Bool {
        serial == other.serial && applicationIdentifier == other.applicationIdentifier
    }
}

/// What apps are signed with.
enum SigningChoice: Codable, Hashable, Sendable {
    case appleID
    case certificate(UUID)
}

/// What is wrong with a certificate or profile.
enum CertificateProblem: Equatable, Sendable {
    case unreadable
    case wrongPassword
    case noPrivateKey
    case expired
    case profileUnreadable
    case profileExpired
    /// The profile was made for another certificate.
    case otherCertificate
    /// This phone is not in the profile's device list.
    case otherPhone
    /// An App Store profile, which allows no phone.
    case noDevices
    /// For Apple TV or Mac apps.
    case otherPlatform
    /// The stored profile lasts longer.
    case older
    /// The profile is for another App ID than the one it should replace.
    case otherAppID
    /// An extra profile for the App ID the certificate's own profile has.
    case mainAppID
    case otherTeam
    /// The stored files or the password are gone.
    case missing
    /// The profile is for apps whose ids start differently.
    case notForApp(String)
    /// A second copy needs an App ID that the profile does not cover.
    case notForCopy
    /// The profile's one App ID is taken by another installed app.
    case appIDTaken(String)

    var message: String {
        switch self {
        case .unreadable: String(localized: "Bu dosya bir .p12 sertifikası değil veya bozuk.")
        case .wrongPassword: String(localized: "Sertifikanın parolası yanlış.")
        case .noPrivateKey: String(localized: "Bu .p12 dosyasında özel anahtar yok. Sertifikayı anahtarıyla birlikte dışa aktarın.")
        case .expired: String(localized: "Sertifikanın süresi dolmuş.")
        case .profileUnreadable: String(localized: "Bu dosya bir .mobileprovision profili değil veya bozuk.")
        case .profileExpired: String(localized: "Profilin süresi dolmuş. Yenisini indirin.")
        case .otherCertificate: String(localized: "Profil bu sertifikayı içermiyor. Bu sertifikayla oluşturulmuş bir profil seçin.")
        case .otherPhone: String(localized: "Profil bu iPhone'u içermiyor. Ayrıntılar'daki UDID'yi geliştirici hesabınıza ekleyip profili yeniden oluşturun.")
        case .noDevices: String(localized: "Bu bir App Store profili ve hiçbir iPhone'a doğrudan kurulamaz. Development veya Ad Hoc profili kullanın.")
        case .otherPlatform: String(localized: "Bu profil iOS için değil.")
        case .older: String(localized: "Preen'deki profilin süresi daha uzun. Hiçbir şey değiştirilmedi.")
        case .otherAppID: String(localized: "Bu profil başka bir App ID için. Onu ayrı bir sertifika olarak ekleyin.")
        case .mainAppID: String(localized: "Sertifikanın kendi profili zaten bu App ID için. Onu değiştirmek için Yeni Profil Ekle'yi kullanın.")
        case .otherTeam: String(localized: "Profil başka bir takıma ait.")
        case .missing: String(localized: "Sertifikanın dosyaları veya parolası bu iPhone'da bulunamadı. Sertifikayı Ayarlar'da silip yeniden ekleyin.")
        case .notForCopy: String(localized: "Bu sertifikanın profili ikinci kopyayı kapsamıyor. Bunun için tüm uygulamalar için geçerli (wildcard) bir profil gerekir.")
        case .notForApp(let appID): String(localized: "Bu sertifikanın profili yalnızca \(appID) ile başlayan uygulamalar için.")
        case .appIDTaken(let name): String(localized: "Bu profil tek bir uygulama içindir ve o yeri \(name) kullanıyor. Önce onu kaldırın.")
        }
    }
}

extension PhoneProblem {
    init(certificate problem: CertificateProblem, details: String? = nil) {
        self.init(.certificate(problem), details: details)
    }
}
