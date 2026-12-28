// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Every line goes to stdout, to Documents/probe.log and to the screen.
@Observable
final class ProbeLog: @unchecked Sendable {
    struct Line: Identifiable {
        let id: Int
        let text: String
    }

    static let shared = ProbeLog()

    /// Read and written on the main thread only.
    private(set) var lines: [Line] = []

    @ObservationIgnored private let queue = DispatchQueue(label: "com.preen.probe.log")
    @ObservationIgnored private var nextID = 0

    /// Passes the backend's notes into the same log.
    func startBackendLog() {
        preen_set_log_handler { message in
            guard let message else { return }
            ProbeLog.shared.write("[backend] " + String(cString: message))
        }
    }

    /// Callable from any thread. Returns once the line is on stdout and in the
    /// file, so it survives the app being killed right afterwards.
    func write(_ message: String) {
        queue.sync {
            let time = Date().formatted(.iso8601.time(includingFractionalSeconds: true))
            for part in Self.redact(message).split(separator: "\n", omittingEmptySubsequences: false) {
                let text = "\(time) \(part)"
                print(text)
                append(text)
                nextID += 1
                let line = Line(id: nextID, text: text)
                DispatchQueue.main.async {
                    self.lines.append(line)
                    if self.lines.count > 2000 { self.lines.removeFirst(self.lines.count - 2000) }
                }
            }
            fflush(stdout)
        }
    }

    /// Keys and certificates have no business in the log. This removes PEM
    /// blocks and long base64 runs in case an error message quotes one.
    private static func redact(_ text: String) -> String {
        text.replacingOccurrences(
            of: "-----BEGIN[\\s\\S]*?(-----END[^-]*-----|$)",
            with: "<redacted>", options: .regularExpression
        )
        .replacingOccurrences(
            of: "[A-Za-z0-9+/]{80,}={0,2}",
            with: "<redacted>", options: .regularExpression
        )
    }

    private func append(_ text: String) {
        let url = URL.documentsDirectory.appending(path: "probe.log")
        let data = Data((text + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
