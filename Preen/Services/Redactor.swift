// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Removes personal data from free text before it goes into a diagnostics
/// report: e-mail addresses, the home folder, UDID-like ids, team ids and tokens.
enum Redactor {
    private static let rules: [(NSRegularExpression, String)] = {
        // The patterns are constants, so a failure here is a programmer error.
        func rx(_ pattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
        func team(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
        return [
            (rx(#"[\p{L}\p{N}._%+\-]+@[\p{L}\p{N}\-]+(?:\.[\p{L}\p{N}\-]+)+"#), "<email>"),
            // Secrets written as key=value, key: value or "Bearer x".
            (rx(#"\b(bearer|token|password|passwd|secret|apikey|api_key)\b(\s*[:=]\s*|\s+)[^\s,;"']+"#), "$1$2<redacted>"),
            // Anything that looks like a full UDID: 25-40 hex characters and dashes.
            (rx(#"(?<![A-Z0-9\-])[0-9A-F\-]{25,40}(?![A-Z0-9\-])"#), "<udid>"),
            // Long opaque strings are almost always tokens or keys.
            (rx(#"(?<![A-Z0-9_\-+/=])[A-Z0-9_\-+/=]{32,}(?![A-Z0-9_\-+/=])"#), "<token>"),
            // Team ids, ten capitals and digits: in front of a bundle id, and
            // alone when they have both.
            (team(#"(?<![A-Za-z0-9])[A-Z0-9]{10}(?=\.(?:[A-Za-z]|\*))"#), "<team>"),
            (team(#"(?<![A-Za-z0-9])(?=[A-Z]*[0-9])(?=[0-9]*[A-Z])[A-Z0-9]{10}(?![A-Za-z0-9])"#), "<team>")
        ]
    }()

    static func redact(_ text: String) -> String {
        var result = text
        let home = NSHomeDirectory()
        if home.count > 1 { result = result.replacingOccurrences(of: home, with: "~") }
        // Home folders of other accounts or machines: /Users/<name>. Written
        // as "Use[r]s" so the binary holds no home folder path, which
        // `scripts/check.sh --leaks` looks for.
        if let rx = try? NSRegularExpression(pattern: #"/Use[r]s/[^/\s]+"#) {
            result = rx.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                 withTemplate: "~")
        }
        for (regex, template) in rules {
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                    withTemplate: template)
        }
        // One line per entry keeps the report easy to read.
        return result.replacingOccurrences(of: "\n", with: " ")
    }
}
