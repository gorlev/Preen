// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Observation

/// .ipa files handed to Preen from outside its window: a double-click or
/// "Open With" in Finder, a drop on the Dock icon, `open -a Preen`, or the
/// "Preen ile Kur" service. The main window imports them into the Library
/// and opens the install sheet for the last one.
///
/// Several files opened together arrive in separate calls (the first one
/// through onOpenURL, the rest through the app delegate), possibly before
/// the window exists; queueing them lets the window import them in one pass
/// and open a single install sheet.
@Observable
@MainActor
final class IncomingFiles {
    static let shared = IncomingFiles()

    private(set) var pending: [URL] = []

    /// Queues the .ipa files among `urls`; anything else is ignored.
    func receive(_ urls: [URL]) {
        let ipas = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "ipa" }
        guard !ipas.isEmpty else { return }
        pending.append(contentsOf: ipas)
    }

    /// Hands over the queued files and empties the queue.
    func takeAll() -> [URL] {
        let urls = pending
        pending = []
        return urls
    }
}

/// Provides Finder's "Preen ile Kur" service (NSServices in Info.plist).
final class IPAServiceProvider: NSObject {
    /// Called by the Services menu; the selector matches NSMessage "installIPA".
    @objc func installIPA(_ pasteboard: NSPasteboard, userData: String?,
                          error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let ipas = urls.filter { $0.pathExtension.lowercased() == "ipa" }
        guard !ipas.isEmpty else {
            error.pointee = String(localized: "Seçilen öğeler arasında IPA dosyası yok.") as NSString
            return
        }
        // Hand the files back to Preen as a regular "open", so they take the
        // same path as a double-click, which also reopens the main window
        // when it was closed.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(ipas, withApplicationAt: Bundle.main.bundleURL,
                                configuration: configuration)
    }
}
