// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Persists imported signing certificates: metadata as JSON, the p12 and
/// provisioning files on disk (for signing), and the p12 password in
/// the Keychain.
struct CertificateStore: Sendable {
    private var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preen/Certificates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var metadataURL: URL { directory.appendingPathComponent("certificates.json") }

    func fileURL(_ name: String) -> URL { directory.appendingPathComponent(name) }

    func load() -> [SigningCertificate] {
        guard let data = try? Data(contentsOf: metadataURL),
              let certs = try? JSONDecoder().decode([SigningCertificate].self, from: data) else {
            return []
        }
        return certs
    }

    func persist(_ certificates: [SigningCertificate]) {
        guard let data = try? JSONEncoder().encode(certificates) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }

    /// Writes the raw signing material and returns the on-disk file names.
    func writeMaterial(id: UUID, p12Data: Data, password: String,
                       provisionData: Data?) throws -> (p12Name: String, provisionName: String?) {
        let p12Name = "\(id.uuidString).p12"
        let provisionName = provisionData.map { _ in "\(id.uuidString).mobileprovision" }
        do {
            try p12Data.write(to: fileURL(p12Name), options: .atomic)
            try Keychain.setPassword(password, for: id)
            if let provisionData, let provisionName {
                try provisionData.write(to: fileURL(provisionName), options: .atomic)
            }
        } catch {
            // Don't leave half-written material behind for a failed import.
            try? FileManager.default.removeItem(at: fileURL(p12Name))
            if let provisionName { try? FileManager.default.removeItem(at: fileURL(provisionName)) }
            Keychain.deletePassword(for: id)
            throw error
        }
        return (p12Name, provisionName)
    }

    func deleteMaterial(for cert: SigningCertificate) {
        if let p12 = cert.p12FileName { try? FileManager.default.removeItem(at: fileURL(p12)) }
        if let prov = cert.provisionFileName { try? FileManager.default.removeItem(at: fileURL(prov)) }
        Keychain.deletePassword(for: cert.id)
    }
}
