// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

enum CertificateImportError: LocalizedError {
    case badPassword
    case invalidP12
    case invalidProfile
    case profileMismatch

    var errorDescription: String? {
        switch self {
        case .badPassword: return String(localized: "p12 parolası hatalı.")
        case .invalidP12: return String(localized: "Geçersiz veya okunamayan .p12 dosyası.")
        case .invalidProfile: return String(localized: "Geçersiz .mobileprovision dosyası.")
        case .profileMismatch: return String(localized: "Profil bu sertifikayla eşleşmiyor gibi görünüyor.")
        }
    }
}

/// Details read from a .p12 signing certificate.
struct P12Info {
    var commonName: String
    var expirationDate: Date
    var teamIdentifier: String?
}

/// Details read from a .mobileprovision profile.
struct ProvisionInfo {
    var name: String
    var teamName: String?
    var teamIdentifier: String?
    var expirationDate: Date?
    var isDevelopment: Bool
    var provisionedDevices: [String]
    var platforms: [String]

    var hasProvisionedDevices: Bool { !provisionedDevices.isEmpty }

    var platform: SigningCertificate.Platform {
        if hasProvisionedDevices { return isDevelopment ? .development : .adhoc }
        return isDevelopment ? .development : .distribution
    }
}

/// Parses Apple signing material with Security.framework (no third-party deps).
enum CertificateImporter {

    // MARK: - p12

    static func parseP12(data: Data, password: String) throws -> P12Info {
        let options = [kSecImportExportPassphrase as String: password] as CFDictionary
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options, &items)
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
            teamIdentifier: organizationalUnit(of: cert)
        )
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

    private static func organizationalUnit(of cert: SecCertificate) -> String? {
        let key = kSecOIDOrganizationalUnitName as String
        guard let values = SecCertificateCopyValues(cert, [key] as CFArray, nil) as? [String: Any],
              let entry = values[key] as? [String: Any] else { return nil }
        return entry[kSecPropertyKeyValue as String] as? String
    }

    // MARK: - mobileprovision

    static func parseProvision(data: Data) throws -> ProvisionInfo {
        guard let dict = try decodeCMSPlist(data) else { throw CertificateImportError.invalidProfile }
        let entitlements = dict["Entitlements"] as? [String: Any]
        let getTaskAllow = entitlements?["get-task-allow"] as? Bool ?? false
        let devices = dict["ProvisionedDevices"] as? [String] ?? []
        let prefix = (dict["ApplicationIdentifierPrefix"] as? [String])?.first
        let teamID = (dict["TeamIdentifier"] as? [String])?.first ?? prefix

        return ProvisionInfo(
            name: dict["Name"] as? String ?? "Provizyon Profili",
            teamName: dict["TeamName"] as? String,
            teamIdentifier: teamID,
            expirationDate: dict["ExpirationDate"] as? Date,
            isDevelopment: getTaskAllow,
            provisionedDevices: devices,
            platforms: dict["Platform"] as? [String] ?? []
        )
    }

    /// Parses the on-disk .mobileprovision (if any) for install-time validation.
    static func parseProvisionFile(at url: URL) -> ProvisionInfo? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? parseProvision(data: data)
    }

    /// Extracts the embedded plist from a CMS (PKCS#7) signed .mobileprovision.
    private static func decodeCMSPlist(_ data: Data) throws -> [String: Any]? {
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
