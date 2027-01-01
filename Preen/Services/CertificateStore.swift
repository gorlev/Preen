// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Persists imported signing certificates: metadata as JSON, the p12 and
/// provisioning files on disk (for signing), and the p12 password in
/// the Keychain.
struct CertificateStore: Sendable {
    /// Tests use a folder of their own.
    var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Preen/Certificates", isDirectory: true)

    private var directory: URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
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

    /// The stored files of the profiles for extensions.
    func extraProfileFiles(of cert: SigningCertificate, where isWanted: (ExtraProfile) -> Bool = { _ in true }) -> [URL] {
        (cert.extraProfiles ?? []).filter(isWanted).map { fileURL($0.fileName) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func deleteMaterial(for cert: SigningCertificate) {
        deleteFiles(of: cert)
        Keychain.deletePassword(for: cert.id)
    }

    func deleteFiles(of cert: SigningCertificate) {
        let names = [cert.p12FileName, cert.provisionFileName].compactMap { $0 } + (cert.extraProfiles ?? []).map(\.fileName)
        for name in names { try? FileManager.default.removeItem(at: fileURL(name)) }
    }
}
