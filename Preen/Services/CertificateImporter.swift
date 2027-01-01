// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

enum CertificateImportError: LocalizedError {
    case badPassword
    case invalidP12
    case invalidProfile
    case profileMismatch
    case profileExpired
    case profileOfOtherTeam
    case profileForOtherPlatform
    case profileOlder
    case mainProfileAppID

    var errorDescription: String? {
        switch self {
        case .badPassword: return String(localized: "p12 parolası hatalı.")
        case .invalidP12: return String(localized: "Geçersiz veya okunamayan .p12 dosyası.")
        case .invalidProfile: return String(localized: "Geçersiz .mobileprovision dosyası.")
        case .profileMismatch: return String(localized: "Profil bu sertifikayla eşleşmiyor gibi görünüyor.")
        case .profileExpired: return String(localized: "Profilin süresi dolmuş. Yenisini indirin.")
        case .profileOfOtherTeam: return String(localized: "Profil başka bir takıma ait.")
        case .profileForOtherPlatform: return String(localized: "Profil, sertifikanın kendi profilinden farklı bir platform için.")
        case .profileOlder: return String(localized: "Bu App ID için daha uzun süreli bir profil zaten var.")
        case .mainProfileAppID: return String(localized: "Sertifikanın kendi profili zaten bu App ID için. Yerine yenisini koymak için sertifikayı yeniden içe aktarın.")
        }
    }
}

/// Details read from a .p12 signing certificate.
struct P12Info {
    var commonName: String
    var expirationDate: Date
    var teamIdentifier: String?
    /// DER bytes of the leaf certificate, to match against a profile.
    var certificateData: Data
    var serialNumber: String?
}

extension ProvisionInfo {
    var platform: SigningCertificate.Platform {
        if hasProvisionedDevices { return isDevelopment ? .development : .adhoc }
        return isDevelopment ? .development : .distribution
    }
}

/// Parses Apple signing material with Security.framework (no third-party deps).
enum CertificateImporter {

    // MARK: - p12

    static func parseP12(data: Data, password: String) throws -> P12Info {
        var options: [String: Any] = [kSecImportExportPassphrase as String: password]
        // On macOS the import otherwise adds the identity to the login keychain
        // as a side effect; Preen only needs to read it.
        if #available(macOS 15.0, *) {
            options[kSecImportToMemoryOnly as String] = true
        }
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess else {
            throw status == errSecAuthFailed ? CertificateImportError.badPassword
                                             : CertificateImportError.invalidP12
        }
        guard let array = items as? [[String: Any]], let first = array.first,
              let identityRef = first[kSecImportItemIdentity as String] else {
            throw CertificateImportError.invalidP12
        }
        let identity = identityRef as! SecIdentity

        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              let cert = certificate else {
            throw CertificateImportError.invalidP12
        }

        return P12Info(
            commonName: commonName(of: cert) ?? "Bilinmeyen Sertifika",
            expirationDate: notAfter(of: cert) ?? Date(),
            teamIdentifier: organizationalUnit(of: cert),
            certificateData: SecCertificateCopyData(cert) as Data,
            serialNumber: serial(of: cert)
        )
    }

    static func serial(ofCertificate der: Data) -> String? {
        SecCertificateCreateWithData(nil, der as CFData).flatMap(serial(of:))
    }

    static func serial(of cert: SecCertificate) -> String? {
        guard let bytes = SecCertificateCopySerialNumberData(cert, nil) as Data? else { return nil }
        return CertificateSerial.normalized(bytes.map { String(format: "%02X", $0) }.joined())
    }

    private static func commonName(of cert: SecCertificate) -> String? {
        var cn: CFString?
        guard SecCertificateCopyCommonName(cert, &cn) == errSecSuccess else { return nil }
        return cn as String?
    }

    private static func notAfter(of cert: SecCertificate) -> Date? {
        let key = kSecOIDX509V1ValidityNotAfter as String
        guard let values = SecCertificateCopyValues(cert, [key] as CFArray, nil) as? [String: Any],
              let entry = values[key] as? [String: Any],
              let seconds = entry[kSecPropertyKeyValue as String] as? Double else { return nil }
        // The value is a CFAbsoluteTime (seconds since 2001-01-01).
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// The subject's OU, which for Apple signing certificates is the team ID.
    /// RDN components are not top-level keys of `SecCertificateCopyValues`;
    /// they are entries inside the subject name section.
    private static func organizationalUnit(of cert: SecCertificate) -> String? {
        let key = kSecOIDX509V1SubjectName as String
        guard let values = SecCertificateCopyValues(cert, [key] as CFArray, nil) as? [String: Any],
              let subject = values[key] as? [String: Any],
              let components = subject[kSecPropertyKeyValue as String] as? [[String: Any]] else { return nil }
        let ou = kSecOIDOrganizationalUnitName as String
        return components.first { ($0[kSecPropertyKeyLabel as String] as? String) == ou }?[kSecPropertyKeyValue as String] as? String
    }

    // MARK: - mobileprovision

    static func parseProvision(data: Data) throws -> ProvisionInfo {
        guard let dict = try decodeCMSPlist(data) else { throw CertificateImportError.invalidProfile }
        return ProvisionInfo(plist: dict)
    }

    /// Parses the on-disk .mobileprovision (if any) for install-time validation.
    static func parseProvisionFile(at url: URL) -> ProvisionInfo? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? parseProvision(data: data)
    }

    /// Extracts the embedded plist from a CMS (PKCS#7) signed .mobileprovision.
    private static func decodeCMSPlist(_ data: Data) throws -> [String: Any]? {
        guard !data.isEmpty else { throw CertificateImportError.invalidProfile }
        var decoder: CMSDecoder?
        guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder else {
            throw CertificateImportError.invalidProfile
        }
        let updateStatus = data.withUnsafeBytes { raw in
            CMSDecoderUpdateMessage(decoder, raw.baseAddress!, raw.count)
        }
        guard updateStatus == errSecSuccess,
              CMSDecoderFinalizeMessage(decoder) == errSecSuccess else {
            throw CertificateImportError.invalidProfile
        }
        var content: CFData?
        guard CMSDecoderCopyContent(decoder, &content) == errSecSuccess,
              let plistData = content as Data? else {
            throw CertificateImportError.invalidProfile
        }
        return try PropertyListSerialization.propertyList(
            from: plistData, format: nil) as? [String: Any]
    }
}
