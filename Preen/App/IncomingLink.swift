// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A link Preen handles: `preen://library` (from the widget) and
/// `preen://source?url=…`, plus the AltStore and SideStore equivalents
/// (`altstore://source?url=…`, `sidestore://source?url=…`).
enum IncomingLink: Equatable {
    case library
    /// The source address as given; adding it validates it.
    case addSource(String)

    /// Nil for file URLs and links Preen does not handle.
    init?(_ url: URL) {
        guard !url.isFileURL else { return nil }
        if url.scheme?.lowercased() == "preen", url.host?.lowercased() == "library" {
            self = .library
            return
        }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.host?.lowercased() == "source",
              let sourceURL = comps.queryItems?.first(where: { $0.name == "url" })?.value,
              !sourceURL.isEmpty else { return nil }
        self = .addSource(sourceURL)
    }
}
