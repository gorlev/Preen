// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

/// A published build of the phone app that carries Preen's signature.
struct SignedPhoneApp: Codable, Hashable, Sendable {
    var release: PhoneAppRelease
    var downloadURL: URL
    var size: Int64?
    var minOSVersion: String?
    var changes: String?
    /// Ed25519 over the whole file, in Base64.
    var signature: String
}

/// `source.json` on Preen's website: an AltStore source with the phone app, so
/// other tools can install it too. A version also has the signature that
/// `scripts/release-ipa.sh` makes; without it Preen does not touch the file.
enum PhoneAppFeed {
    static let address = URL(string: "https://gorlev.github.io/Preen/source.json")!
    /// The key of the Mac app's updates, `SUPublicEDKey` in project.yml.
    static let publicKey = "XnYwjNuZfcz5hbmNdPBuVtlM28ViWSH3vRJMcRPody8="

    enum Answer: Equatable, Sendable {
        /// The newest signed build; nil when none is published.
        case newest(SignedPhoneApp?)
        case unreachable
    }

    @Sendable static func fetch() async -> Answer {
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .unreachable }
        // The file is not there before the first release of the phone app.
        if status == 404 { return .newest(nil) }
        return status == 200 ? .newest(newest(in: data)) : .unreachable
    }

    /// Versions that are incomplete or not signed do not count.
    static func newest(in data: Data) -> SignedPhoneApp? {
        guard let source = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        return source.apps.filter { $0.bundleIdentifier == PhoneTransfer.phoneBundleIdentifier }
            .flatMap(\.versions).compactMap(\.app)
            .max { $1.release.isNewer(than: $0.release) }
    }

    /// Whether the file is the one that was signed. Blocking.
    static func isSigned(_ file: URL, by signature: String, key: String = publicKey) -> Bool {
        guard let key = Data(base64Encoded: key), let signature = Data(base64Encoded: signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return key.isValidSignature(signature, for: data)
    }

    private struct File: Decodable {
        struct App: Decodable {
            var bundleIdentifier: String
            var versions: [Version]
        }

        struct Version: Decodable {
            var version: String?
            var buildVersion: String?
            var downloadURL: String?
            var size: Int64?
            var minOSVersion: String?
            var localizedDescription: String?
            var edSignature: String?

            var app: SignedPhoneApp? {
                guard let version, let buildVersion, let edSignature, !edSignature.isEmpty,
                      let url = downloadURL.flatMap(URL.init(string:)), url.scheme == "https" else { return nil }
                return SignedPhoneApp(release: PhoneAppRelease(version: version, build: buildVersion), downloadURL: url, size: size,
                                      minOSVersion: minOSVersion, changes: localizedDescription, signature: edSignature)
            }
        }

        var apps: [App]
    }
}
