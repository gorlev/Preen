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
    /// DER bytes of the leaf certificate, to match against a profile.
    var certificateData: Data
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
    /// Enterprise (in-house) profiles install on any device and carry no list.
    var provisionsAllDevices: Bool = false
    /// DER bytes of every certificate the profile authorizes.
    var developerCertificates: [Data] = []
    /// The `application-identifier` apps signed with this profile get.
    var applicationIdentifier: String?

    var hasProvisionedDevices: Bool { !provisionedDevices.isEmpty }

    /// False when the profile lists its certificates and `der` is not one of them.
    func authorizes(certificate der: Data) -> Bool {
        developerCertificates.isEmpty || developerCertificates.contains(der)
    }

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
            certificateData: SecCertificateCopyData(cert) as Data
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
            platforms: dict["Platform"] as? [String] ?? [],
            provisionsAllDevices: dict["ProvisionsAllDevices"] as? Bool ?? false,
            developerCertificates: dict["DeveloperCertificates"] as? [Data] ?? [],
            applicationIdentifier: entitlements?["application-identifier"] as? String
        )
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
