// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A link Preen handles: `preen://library` (from the widget), `preen://renew`
/// (renews every app on the iPhone, for a shortcut) and links that add a source, in the forms web pages use: `preen://source?url=…`,
/// `preen://altstoresource?url=…` and `preen://source/https://…`. The Mac app
/// takes them with the `altstore` and `sidestore` schemes too.
enum IncomingLink: Equatable {
    case library
    case renew
    /// The source address as given; adding it validates it.
    case addSource(String)

    private static let sourceHosts: Set<String> = ["source", "altstoresource", "addsource", "add-source"]

    /// Nil for file URLs and links Preen does not handle.
    init?(_ url: URL) {
        guard !url.isFileURL else { return nil }
        let host = url.host?.lowercased() ?? ""
        if url.scheme?.lowercased() == "preen", let own = ["library": Self.library, "renew": .renew][host] {
            self = own
            return
        }
        guard Self.sourceHosts.contains(host), let address = Self.address(in: url) else { return nil }
        self = .addSource(address)
    }

    private static func address(in url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if let value = parts.queryItems?.first(where: { $0.name.lowercased() == "url" })?.value {
            // Pages often leave the address as it is; what follows an "&" is
            // then still part of it.
            let raw = parts.percentEncodedQuery ?? ""
            if let start = raw.range(of: "url=http", options: .caseInsensitive), value.contains("?"), raw[start.upperBound...].contains("://") {
                return "http" + raw[start.upperBound...]
            }
            return value.isEmpty ? nil : value
        }
        // The address right after the slash, with its own query.
        guard let start = url.absoluteString.range(of: #"^[^:]+://[^/]+/"#, options: .regularExpression) else { return nil }
        let rest = String(url.absoluteString[start.upperBound...])
        let address = rest.removingPercentEncoding.flatMap { rest.contains("://") ? nil : $0 } ?? rest
        return ["http://", "https://"].contains { address.lowercased().hasPrefix($0) } ? address : nil
    }
}
