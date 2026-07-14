// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum SignerError: LocalizedError {
    case missingMaterial

    var errorDescription: String? {
        switch self {
        case .missingMaterial: return String(localized: "Sertifikaya ait .p12 dosyası bulunamadı.")
        }
    }
}

/// Swift-facing wrapper over `ZsignBridge`: re-signs an .ipa with a stored
/// signing certificate (its p12 + provisioning profile, password from Keychain).
enum Signer {
    static func sign(ipaURL: URL, outputURL: URL,
                     certificate: SigningCertificate, store: CertificateStore) throws {
        guard let p12Name = certificate.p12FileName else { throw SignerError.missingMaterial }
        let p12Path = store.fileURL(p12Name).path
        let provisionPath = certificate.provisionFileName.map { store.fileURL($0).path }
        let password = Keychain.password(for: certificate.id) ?? ""

        try ZsignBridge.signIPA(atPath: ipaURL.path,
                                outputPath: outputURL.path,
                                p12Path: p12Path,
                                provisionPath: provisionPath,
                                password: password)
    }
}
