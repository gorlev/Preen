// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// An Apple TV that is paired with this phone. Its pairing record holds a
/// private key and is kept by the backend, in a folder of its own.
struct AppleTV: Codable, Identifiable, Equatable, Sendable {
    /// The UDID.
    var id: String
    var name: String
    /// Empty while the Apple TV has not told it.
    var systemVersion = ""
}

/// One in pairing mode, found on the network.
struct AppleTVCandidate: Decodable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
}

/// An app this phone has installed on an Apple TV. These are never among the
/// phone's own apps, nor in what the Mac is told.
struct AppleTVApp: Codable, Identifiable, Equatable, Sendable {
    /// The one it was installed under.
    var bundleIdentifier: String
    /// The one in the .ipa.
    var originalIdentifier: String
    var name: String
    var version: String
    var appleTV: AppleTV.ID
    var installedAt: Date
    var expiresAt: Date?

    // Nil in what versions before this noted.
    /// The changes made while signing, for the next install.
    var options: SigningOptions?
    /// Whether an Apple ID or the user's certificate signed it.
    var mode: SigningMode?
    /// The signed `application-identifier`.
    var applicationIdentifier: String?
    /// Of the certificate it was signed with.
    var certificateSerial: String?
    /// See `InstallRecord.inPlaceAppID` and `.capabilities`.
    var inPlaceAppID: String?
    var capabilities: [BundleCapabilities]?

    var id: String { "\(appleTV) \(bundleIdentifier)" }

    enum Renewal: Equatable, Sendable {
        case here
        /// Waits for a new profile from the user, and an install with it.
        case ownCertificate
        case otherAccount
        /// It is not known what signed it.
        case needsInstall
    }

    func renewal(for account: PhoneTransfer.Account?) -> Renewal {
        if mode == .certificate { return .ownCertificate }
        guard mode == .appleID, applicationIdentifier != nil, certificateSerial?.isEmpty == false else { return .needsInstall }
        return RenewalRules.isFromOtherAccount(applicationIdentifier, than: account) ? .otherAccount : .here
    }
}

extension SigningOptions {
    /// Without what has no meaning on an Apple TV. Its icons are layered and in
    /// the asset catalog, where signing cannot replace them.
    var forAppleTV: SigningOptions {
        var copy = self
        (copy.removeDeviceLimits, copy.enableFileSharing, copy.pushNotifications) = (false, false, nil)
        (copy.iconID, copy.iconURL) = (nil, nil)
        return copy
    }
}

/// What Preen remembers about Apple TVs (`apple-tv.json`).
struct AppleTVList: Codable, Equatable, Sendable {
    var tvs: [AppleTV] = []
    var apps: [AppleTVApp] = []
    /// Where the last app went.
    var lastUsed: AppleTV.ID?

    /// A TV that was paired again keeps its apps.
    mutating func add(_ tv: AppleTV) {
        tvs = (tvs.filter { $0.id != tv.id } + [tv]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    mutating func forget(_ id: AppleTV.ID) {
        tvs.removeAll { $0.id == id }
        apps.removeAll { $0.appleTV == id }
        if lastUsed == id { lastUsed = nil }
    }

    mutating func add(_ app: AppleTVApp) {
        apps = apps.filter { $0.id != app.id } + [app]
        lastUsed = app.appleTV
    }

    mutating func renew(_ id: AppleTVApp.ID, until date: Date) {
        if let index = apps.firstIndex(where: { $0.id == id }) { apps[index].expiresAt = date }
    }

    /// Drops the apps that are gone from the Apple TV.
    mutating func take(_ installed: [DeviceApp], on id: AppleTV.ID) {
        let found = Set(installed.map(\.bundleIdentifier))
        apps.removeAll { $0.appleTV == id && !found.contains($0.bundleIdentifier) }
    }

    /// What runs out first comes first.
    func apps(on id: AppleTV.ID) -> [AppleTVApp] {
        apps.filter { $0.appleTV == id }.sorted { ($0.expiresAt ?? .distantFuture, $0.name) < ($1.expiresAt ?? .distantFuture, $1.name) }
    }
}

/// Which apps go to an Apple TV, and when one cannot, as plain functions.
enum AppleTVRules {
    /// Whether an app runs on Apple TV alone. An empty list means that it is not
    /// known yet.
    static func isForAppleTV(_ families: [Int]) -> Bool {
        families.contains(3) && !families.contains(1) && !families.contains(2)
    }

    /// The same for what is known of a build; nil when it does not say.
    static func platform(of families: [Int]) -> AppPlatform? {
        if isForAppleTV(families) { return .tvos }
        return families.contains(1) || families.contains(2) ? .ios : nil
    }

    /// The one to install on without being asked: the only one, or the one
    /// used last. Nil when the user has to choose.
    static func target(in list: AppleTVList, chosen: AppleTV.ID?) -> AppleTV.ID? {
        let ids = list.tvs.map(\.id)
        if let chosen, ids.contains(chosen) { return chosen }
        if let last = list.lastUsed, ids.contains(last) { return last }
        return ids.count == 1 ? ids[0] : nil
    }

    /// Why an Apple TV cannot run an app, as far as it is known.
    static func refusal(families: [Int], isEncrypted: Bool = false, minOSVersion: String?, systemVersion: String) -> PhoneProblem? {
        if isEncrypted { return PhoneProblem(.encryptedApp) }
        // Unknown is not good enough here.
        guard isForAppleTV(families) else {
            return PhoneProblem(.appleTV(.otherPlatform), details: "UIDeviceFamily \(families)")
        }
        guard let minOSVersion, !systemVersion.isEmpty,
              !SystemVersion.isSupported(minimum: minOSVersion, on: systemVersion) else { return nil }
        return PhoneProblem(.appleTV(.systemTooOld(minOSVersion)))
    }

    /// What the backend's message about a pairing means. A wrong code is
    /// reported as a failed proof or as a refusal after it was sent.
    static func pairingProblem(_ message: String, sentCode: Bool) -> PhoneProblem {
        let refusals = ["SRP auth failed", "missing server proof", "Pairing rejected"]
        let isRefusal = refusals.contains { message.localizedCaseInsensitiveContains($0) }
        return PhoneProblem(.appleTV(isRefusal && sentCode ? .wrongCode : .notPaired), details: message)
    }

    /// What a failed call to an Apple TV means.
    static func problem(_ problem: PhoneProblem) -> PhoneProblem {
        guard problem.kind == .device, let details = problem.details else {
            return problem.kind == .device ? PhoneProblem(.appleTV(.unreachable)) : problem
        }
        if details.contains("was not found on the local network") { return PhoneProblem(.appleTV(.notFound), details: details) }
        if details.contains("Pair verify failed") { return PhoneProblem(.appleTV(.pairingRejected), details: details) }
        if ["no wireless pairing", "no identity key"].contains(where: details.contains) {
            return PhoneProblem(.appleTV(.recordMissing), details: details)
        }
        if ["misagent operation failed", "misagent: service not found"].contains(where: details.contains) {
            return PhoneProblem(.appleTV(.profileRefused), details: details)
        }
        let known = problem.asInstallProblem
        switch known.kind {
        case .noPlace: return PhoneProblem(.appleTV(.noPlace), details: details)
        case .installRefused: return PhoneProblem(.appleTV(.refused), details: details)
        case .otherTeam, .signedDifferently: return PhoneProblem(.appleTV(.signedDifferently), details: details)
        default: return PhoneProblem(.appleTV(.unreachable), details: details)
        }
    }

    /// Whether to extend an app without being asked. The automation may run only
    /// every three days and find the Apple TV asleep, so there has to be time
    /// for another try; an app that lasts a year gets more of them.
    static func isDue(_ app: AppleTVApp, account: PhoneTransfer.Account?, now: Date) -> Bool {
        guard let account, app.renewal(for: account) == .here else { return false }
        guard let expiry = app.expiresAt else { return true }
        let team = RenewalRules.team(for: app.applicationIdentifier, in: account)
        let isPaid = account.teams.first { $0.id == team }?.isFree == false
        return expiry.timeIntervalSince(now) <= (isPaid ? 14 : 5) * 86_400
    }

    /// Why an app was not renewed, with what helps on an Apple TV.
    static func renewalProblem(_ problem: PhoneProblem) -> PhoneProblem {
        switch problem.kind {
        case .otherApplication, .otherCertificate, .unknownApplication, .apple(.appIDMissing), .apple(.certificateLimit):
            PhoneProblem(.appleTV(.needsInstall), details: problem.details)
        case .otherTeam: PhoneProblem(.appleTV(.otherAccount), details: problem.details)
        default: problem
        }
    }
}

enum AppleTVProblem: Equatable, Sendable {
    /// Asleep, switched off or in another network.
    case notFound
    /// Found, but the connection failed or ended.
    case unreachable
    case wrongCode
    /// The pairing ended without one.
    case notPaired
    /// Something else that pairs the same way.
    case otherDevice
    /// Its pairing record is gone.
    case recordMissing
    /// It no longer knows this phone.
    case pairingRejected
    /// An app from a source or link turned out to be one for Apple TV.
    case appIsForAppleTV
    /// An app for iPhone or iPad.
    case otherPlatform
    /// The tvOS version the app needs.
    case systemTooOld(String)
    case noPlace
    case refused
    /// The installed copy has another App ID or signer.
    case signedDifferently
    /// Who signed the installed copy could not be read.
    case unknownSigner
    /// The install ended without an error, but the app is not there.
    case notInstalled
    /// A profile for iPhone or Mac apps.
    case profilePlatform
    /// None of the paired Apple TVs is in the profile.
    case notInProfile

    // Renewing
    /// The app's App ID or certificate does not fit a new profile.
    case needsInstall
    case otherAccount
    case profileRefused
    /// Deleted on the Apple TV.
    case appMissing
    /// The profile was sent, but the Apple TV does not show it.
    case unconfirmed
    case notLater

    var message: String {
        switch self {
        case .notFound: String(localized: "Apple TV bulunamadı. Açık olduğundan ve aynı Wi-Fi ağında bulunduğundan emin olup yeniden deneyin.")
        case .unreachable: String(localized: "Apple TV ile bağlantı kurulamadı ya da yarıda kesildi. Apple TV'yi uyandırıp yeniden deneyin.")
        case .wrongCode: String(localized: "Kod yanlış. Yeniden deneyin, Apple TV yeni bir kod gösterir.")
        case .notPaired: String(localized: "Eşleştirme tamamlanamadı. Apple TV'de eşleştirme ekranını açık tutup yeniden deneyin.")
        case .otherDevice: String(localized: "Bu aygıt bir Apple TV değil.")
        case .pairingRejected: String(localized: "Apple TV bu iPhone'un eşleştirmesini artık tanımıyor. Ayarlar'da Apple TV'yi unutup yeniden eşleştirin.")
        case .recordMissing: String(localized: "Bu Apple TV'nin eşleştirme bilgisi bulunamadı. Ayarlar'da Apple TV'yi unutup yeniden eşleştirin.")
        case .appIsForAppleTV: String(localized: "Bu uygulama Apple TV için yapılmış. Apple TV'ye kurmak için yeniden deneyin.")
        case .otherPlatform: String(localized: "Bu uygulama Apple TV için yapılmamış.")
        case .systemTooOld(let minimum): String(localized: "Bu uygulama tvOS \(minimum) veya üstünü gerektiriyor.")
        case .noPlace: String(localized: "Ücretsiz hesapla bir Apple TV'de en fazla 3 uygulama bulunabilir. Önce Apple TV'de birini silin.")
        case .refused: String(localized: "Apple TV uygulamayı kurmadı.")
        case .signedDifferently: String(localized: "Apple TV'deki kopya başka bir App ID veya hesapla imzalanmış ve üzerine kurulamaz. Önce onu Apple TV'de silin; içindeki veriler de silinir.")
        case .unknownSigner: String(localized: "Apple TV'deki kopyanın imzası okunamadığı için üzerine kurulmadı. Yeniden deneyin.")
        case .notInstalled: String(localized: "Kurulum bitti, ama uygulama Apple TV'de görünmüyor. Yeniden deneyin.")
        case .profilePlatform: String(localized: "Bu profil tvOS için değil.")
        case .notInProfile: String(localized: "Profil eşleştirdiğiniz Apple TV'yi içermiyor. Ayrıntılar'daki UDID'yi geliştirici hesabınıza ekleyip bir Development veya Ad Hoc profili oluşturun.")
        case .needsInstall: String(localized: "Yenilemek için uygulamayı bir kez yeniden kurun. Verileri yerinde kalır.")
        case .otherAccount: String(localized: "Başka bir Apple ID ile imzalanmış. Yenilemek için Ayarlar'da o hesapla giriş yapın.")
        case .profileRefused: String(localized: "Yeni profil Apple TV'ye yüklenemedi. Süreyi uzatmak için uygulamayı yeniden kurun.")
        case .appMissing: String(localized: "Uygulama artık Apple TV'de yok.")
        case .unconfirmed: String(localized: "Yeni profil gönderildi, ama Apple TV'de doğrulanamadı. Yeniden deneyin.")
        case .notLater: String(localized: "Yeni profil yüklendi, ama bitiş tarihi uzamadı. Biraz sonra yeniden deneyin.")
        }
    }
}
