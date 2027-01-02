// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Why something did not work: a sentence for the user, and the technical
/// text for the details.
struct PhoneProblem: Error, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// The user closed a sheet the work was waiting for.
        case cancelled
        case noWiFi
        case localNetworkDenied
        /// This phone's own services did not answer.
        case device
        case signInNeeded
        case apple(AppleIDError.Kind)
        /// The profile Apple gave is for another App ID.
        case otherApplication
        /// The certificate the app was signed with is not in the profile.
        case otherCertificate
        case unknownApplication
        case notRenewableHere
        /// The profile was installed, but the app does not run longer.
        case notLater
        /// The profile was installed, but could not be read back.
        case unconfirmed
        /// This phone answered, but did not take the new profile.
        case profileRefused
        case transferUnreadable
        case transferTooNew
        case storage
        /// An error nobody thought of.
        case unexpected

        // Installing and removing apps
        /// Another install is running.
        case busy
        /// The Mac has not set Preen up on this phone yet.
        case notSetUp
        case unreadableFile
        case insecureLink
        case download
        /// The server answered, but not with the file.
        case downloadRefused
        /// The download is not the app the source listed.
        case otherFile
        case encryptedApp
        /// For Apple TV or iPad only.
        case otherPlatform
        case padOnly
        /// The iOS version the app needs.
        case systemTooOld(String)
        /// Preen cannot replace or remove itself.
        case isPreen
        /// What was downloaded is not the new Preen that was announced.
        case notFromPreen
        /// The old one still runs after its update.
        case preenNotUpdated
        /// The installed copy belongs to a team this Apple ID does not have.
        case otherTeam
        /// The app has tweaks or other files that are on the Mac.
        case macFilesNeeded
        case noPlace
        /// None of the keys on this phone has a certificate of the account.
        case certificateMissing
        /// Apple allows the account no other certificate, and none of them has
        /// its key on this phone.
        case certificateElsewhere
        /// The installed copy has another App ID or signer, so iOS would not
        /// let this one take its place.
        case signedDifferently
        case certificate(CertificateProblem)
        case pairing(PairingProblem)
        case appleTV(AppleTVProblem)
        /// A chosen certificate, profile or pairing file.
        case fileUnreadable
        case pictureUnreadable
        case noSpace
        /// A free account cannot sign the app's VPN.
        case vpnNeedsPaidAccount
        /// The App ID does not allow the app's VPN, and Preen may not change it.
        case networkExtensionsOff
        /// The App ID does not allow push notifications.
        case notificationsOff
        case signing
        case installRefused
        /// The install ended without an error, but the app is not there.
        case notInstalled
        /// The app was installed, but could not be checked.
        case installUnconfirmed
        case notRemoved

        // Installing without Wi-Fi
        /// The app's id or version does not fit into the manifest.
        case webInstallNotPossible
        /// There was no manifest, or iOS did not take the link to it.
        case webInstallFailed
        /// The user declined, or iOS did not fetch anything.
        case webInstallNotBegun
        case webInstallCut
        /// iOS has the whole app and does not say what became of it.
        case webInstallUnconfirmed
    }

    var kind: Kind
    var details: String?

    init(_ kind: Kind, details: String? = nil) {
        self.kind = kind
        self.details = details
    }

    init(apple failure: BackendJSON.Failure) {
        let details = failure.code.map { "\(failure.message) (\($0))" } ?? failure.message
        switch failure.kind {
        case "sessionExpired", "sessionMissing": self.init(.signInNeeded, details: details)
        case "certificateMissing": self.init(.certificateMissing, details: details)
        default: self.init(.apple(AppleIDError.Kind(rawValue: failure.kind ?? "") ?? .other), details: details)
        }
    }

    init(_ error: AppleIDError) {
        self.init(.apple(error.kind), details: error.code.map { "\(error.message) (\($0))" } ?? error.message)
    }

    /// For "Ayrıntılar". Without the words of a service, a failure Preen cannot
    /// explain at least has its name there, for a report.
    var technicalText: String? {
        if let details, !details.isEmpty { return details }
        let unexplained: [Kind] = [.device, .unexpected, .signing, .installRefused, .notInstalled, .notRemoved, .notLater, .preenNotUpdated,
                                   .webInstallFailed, .webInstallCut, .appleTV(.unreachable), .appleTV(.refused),
                                   .appleTV(.notInstalled), .appleTV(.notLater)]
        return unexplained.contains(kind) ? ProblemReport.label(of: kind) : nil
    }

    /// For errors of any type.
    static func from(_ error: Error) -> PhoneProblem {
        switch error {
        case let problem as PhoneProblem: problem
        case let error as AppleIDError: PhoneProblem(error)
        case is CancellationError: PhoneProblem(.cancelled)
        default: PhoneProblem(isAboutWriting(error as NSError) ? .storage : .unexpected, details: "\(error)")
        }
    }

    private static func isAboutWriting(_ error: NSError) -> Bool {
        error.domain == NSPOSIXErrorDomain || error.domain == NSCocoaErrorDomain && (512...642).contains(error.code)
    }

    /// What the backend's message about this phone's services means. Most
    /// often it is a connection that failed.
    init(device message: String) {
        let kind: Kind = if message.contains("device does not have pairing file") {
            .pairing(.otherPhone)
        } else if message.contains("not a Lockdown pairing record") {
            .pairing(.unreadable)
        } else {
            .device
        }
        self.init(kind, details: message)
    }

    /// An install the phone answered, but did not carry out. The backend quotes
    /// the installer's own error; anything else is a lost connection.
    var asInstallProblem: PhoneProblem {
        guard kind == .device, let details else { return self }
        if details.contains("maximum number of installed apps") { return PhoneProblem(.noPlace, details: details) }
        if details.contains("MismatchedApplicationIdentifierEntitlement") {
            // It quotes both: "(TEAM.new.id) … (TEAM.old.id)". One team can
            // have signed the app under two App IDs.
            let teams = details.matches(of: /\(([A-Z0-9]+)\.[^()\s]+\)/).map(\.output.1)
            return PhoneProblem(teams.count == 2 && teams[0] == teams[1] ? .signedDifferently : .otherTeam, details: details)
        }
        let answers = ["returned from device", "verification failed", "operation failed", "malformed package"]
        return answers.contains { details.contains($0) } ? PhoneProblem(.installRefused, details: details) : self
    }

    /// A profile or removal this phone answered, but did not carry out.
    func answered(as kind: Kind) -> PhoneProblem {
        let answers = ["operation failed", "returned from device"]
        guard self.kind == .device, let details, answers.contains(where: details.contains) else { return self }
        return PhoneProblem(kind, details: details)
    }

    var message: String {
        switch kind {
        case .cancelled:
            String(localized: "Yenileme durduruldu.")
        case .noWiFi:
            String(localized: "Wi-Fi bağlantısı yok.")
        case .localNetworkDenied:
            String(localized: "Preen'in yerel ağ izni kapalı.")
        case .device:
            String(localized: "Preen bu iPhone'a bağlanamadı. Wi-Fi bağlantınızı kontrol edip yeniden deneyin.")
        case .signInNeeded:
            String(localized: "Apple ID ile giriş yapmanız gerekiyor.")
        case .apple(let kind):
            Self.message(for: kind)
        case .otherApplication:
            String(localized: "Apple'ın verdiği profil bu uygulamaya uymuyor. Mac'ten yenileyin.")
        case .otherCertificate:
            String(localized: "Apple'ın verdiği profilde uygulamanın imzalandığı sertifika yok. Mac'ten yenileyin.")
        case .unknownApplication:
            String(localized: "Uygulamanın imzası okunamadı. Mac'ten yenileyin.")
        case .notRenewableHere:
            String(localized: "Mac'ten yenileyin.")
        case .notLater:
            String(localized: "Yeni profil yüklendi, ama bitiş tarihi uzamadı. Mac'ten yenileyin.")
        case .unconfirmed:
            String(localized: "Yeni profil yüklendi, ama bitiş tarihi doğrulanamadı. Listeyi aşağı çekerek kontrol edin.")
        case .profileRefused:
            String(localized: "iOS yeni profili yüklemedi. Mac'ten yenileyin.")
        case .transferUnreadable:
            String(localized: "Mac'ten gelen bilgiler okunamadı. Mac'teki Preen'den yeniden kurun.")
        case .transferTooNew:
            String(localized: "Mac'teki Preen daha yeni. Bu iPhone'daki Preen'i Mac'ten güncelleyin.")
        case .storage:
            String(localized: "Bilgiler bu iPhone'a kaydedilemedi. Boş alanı kontrol edip yeniden deneyin.")
        case .unexpected:
            String(localized: "Beklenmeyen bir hata oluştu. Yeniden deneyin.")
        default:
            installMessage
        }
    }

    private var installMessage: String {
        switch kind {
        case .busy:
            String(localized: "Preen şu anda başka bir iş yapıyor. Bitince yeniden deneyin.")
        case .notSetUp:
            String(localized: "Önce Preen'in kurulumunu tamamlayın.")
        case .unreadableFile:
            String(localized: "Dosya açılamadı. Geçerli bir .ipa dosyası olduğundan emin olun.")
        case .insecureLink:
            String(localized: "Bağlantı güvenli değil. Yalnızca https adreslerinden indirilebilir.")
        case .download:
            String(localized: "Uygulama indirilemedi. İnternet bağlantınızı kontrol edip yeniden deneyin.")
        case .downloadRefused:
            String(localized: "Sunucu dosyayı vermedi. Bağlantı eskimiş olabilir; daha sonra yeniden deneyin.")
        case .otherFile:
            String(localized: "İndirilen dosya başka bir uygulama içeriyor. Kurulmadı.")
        case .encryptedApp:
            String(localized: "Bu dosya App Store'un şifrelemesini taşıyor ve yeniden imzalanınca açılmaz. Şifresiz bir .ipa kullanın.")
        case .otherPlatform:
            String(localized: "Bu uygulama iPhone için yapılmamış.")
        case .padOnly:
            String(localized: "Bu uygulama yalnızca iPad için yayımlanmış.")
        case .systemTooOld(let minimum):
            String(localized: "Bu uygulama iOS \(minimum) veya üstünü gerektiriyor.")
        case .isPreen:
            String(localized: "Preen bu dosyayla güncellenemez ve kendini kaldıramaz. Yeni sürümü çıkınca Uygulamalarım'da Preen'in yanında “Güncelle” görünür.")
        case .notFromPreen:
            String(localized: "İndirilen dosya Preen'in yayımladığı sürüm değil. Kurulmadı.")
        case .preenNotUpdated:
            String(localized: "Preen güncellenemedi, önceki sürüm çalışmaya devam ediyor. Yeniden deneyin.")
        case .otherTeam:
            String(localized: "Kurulu uygulama başka bir hesapla imzalanmış. Mac'ten güncelleyin.")
        case .macFilesNeeded:
            String(localized: "Bu uygulamaya Mac'te tweak veya başka dosyalar eklenmiş. Kaybolmamaları için Mac'ten güncelleyin.")
        case .noPlace:
            String(localized: "Ücretsiz hesapla bir iPhone'da en fazla 3 uygulama bulunabilir. Önce birini kaldırın.")
        case .certificateMissing:
            String(localized: "İmza sertifikası bu iPhone'da kullanılamıyor. Biraz sonra yeniden deneyin.")
        case .certificateElsewhere:
            String(localized: "Apple bu hesap için yeni bir sertifika vermiyor. Hesabın sertifikası başka bir bilgisayarda. O Mac'teki Preen'den bu iPhone'a aktarın ya da kullanmadığınız sertifikayı kendiniz iptal edin.")
        case .signedDifferently:
            String(localized: "Kurulu kopya başka bir App ID veya hesapla imzalanmış ve üzerine kurulamaz. Önce onu kaldırın; içindeki veriler de silinir.")
        case .certificate(let problem):
            problem.message
        case .pairing(let problem):
            problem.message
        case .appleTV(let problem):
            problem.message
        case .fileUnreadable:
            String(localized: "Dosya okunamadı.")
        case .pictureUnreadable:
            String(localized: "Bu görsel okunamadı. Başka bir görsel seçin.")
        case .noSpace:
            String(localized: "Bu iPhone'da yeterli boş alan yok.")
        case .vpnNeedsPaidAccount:
            String(localized: "Bu uygulamada VPN (ağ uzantısı) var. Apple bunu ücretsiz hesaplarda imzalatmaz: uygulama kurulur, ama VPN'i çalışmaz. VPN için ücretli bir Apple Developer hesabı gerekir.")
        case .networkExtensionsOff:
            String(localized: "Bu uygulamanın App ID'sinde Network Extensions açık değil; VPN'i çalışmazdı. Hiçbir şey kurulmadı. developer.apple.com adresinde App ID için Network Extensions'ı açıp yeniden deneyin.")
        case .notificationsOff:
            String(localized: "Apple bu uygulamanın App ID'sinde Push Notifications'a izin vermedi; bildirimler gelmezdi. Hiçbir şey kurulmadı.")
        case .signing:
            String(localized: "Uygulama imzalanamadı.")
        case .installRefused:
            String(localized: "iOS uygulamayı kurmadı.")
        case .notInstalled:
            String(localized: "Kurulum bitti, ama uygulama bu iPhone'da görünmüyor. Yeniden deneyin.")
        case .installUnconfirmed:
            String(localized: "Uygulama kuruldu, ama bitiş tarihi doğrulanamadı. Listeyi aşağı çekerek kontrol edin.")
        case .notRemoved:
            String(localized: "Uygulama kaldırılamadı.")
        case .webInstallNotPossible:
            String(localized: "Bu uygulamanın kimliği veya sürüm numarası Wi-Fi olmadan kurmaya uygun değil. Bir Wi-Fi ağına bağlanıp yeniden deneyin.")
        case .webInstallFailed:
            String(localized: "Kurulum iOS'a iletilemedi. İnternet bağlantınızı kontrol edip yeniden deneyin.")
        case .webInstallNotBegun:
            String(localized: "iOS kurulumu başlatmadı. Yeniden deneyin ve iOS sorduğunda onaylayın.")
        case .webInstallCut:
            String(localized: "iOS uygulamanın tamamını almadı. Yeniden deneyin.")
        case .webInstallUnconfirmed:
            String(localized: "Uygulama birazdan Ana Ekran'da görünür. iOS sonucu bildirmediği için Preen bunu Wi-Fi'ye bağlandığınızda kontrol eder.")
        default:
            ""
        }
    }

    private static func message(for kind: AppleIDError.Kind) -> String {
        switch kind {
        case .wrongPassword:
            String(localized: "E-posta adresi veya parola yanlış.")
        case .signInRefused:
            String(localized: "Apple girişi reddetti. E-posta adresinizi ve parolanızı kontrol edin. Doğruysalar Preen'in bu sürümü eskimiş olabilir.")
        case .signInNeeded:
            String(localized: "Apple ID ile giriş yapmanız gerekiyor.")
        case .wrongCode:
            String(localized: "Doğrulama kodu yanlış ya da süresi dolmuş. Lütfen size gönderilen son kodu girin.")
        case .anisette:
            String(localized: "Giriş için gereken cihaz doğrulaması yapılamadı. Biraz sonra yeniden deneyin.")
        case .locked:
            String(localized: "Apple ID hesabınız güvenlik nedeniyle kilitlendi. Kilidi iforgot.apple.com adresinden açtıktan sonra yeniden deneyin.")
        case .appIDLimit:
            String(localized: "Ücretsiz hesabın 7 günde 10 App ID sınırına ulaşıldı. Birkaç gün sonra yeniden deneyin.")
        case .appIDMissing:
            String(localized: "Uygulamanın App ID'si bu Apple ID'nin hesabında bulunamadı. Mac'ten yenileyin.")
        case .certificateLimit:
            String(localized: "Uygulamanın sertifikası kullanılamıyor. Mac'ten yenileyin.")
        case .distributionCertificateLimit:
            String(localized: "Apple bu hesap için yeni bir dağıtım sertifikası vermiyor. developer.apple.com adresinde kullanmadığınız bir dağıtım sertifikasını iptal edip yeniden deneyin.")
        case .network:
            String(localized: "Apple sunucularına ulaşılamadı. İnternet bağlantınızı kontrol edip yeniden deneyin.")
        case .other:
            String(localized: "Apple isteği tamamlamadı. Biraz sonra yeniden deneyin.")
        }
    }
}
