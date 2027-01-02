// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A short text about one problem that the user can share or copy. Preen sends
/// it nowhere. It names no account, team, device or app, no file and no full
/// device id: what the caller knows by name goes into `names`, the rest is
/// recognized by its form.
struct ProblemReport {
    enum Account: String {
        case free, paid, certificate
        case none = "not signed in"
    }

    /// Like "PreenMobile 0.8 (27)".
    var app: String
    /// Like "iOS 18.1".
    var system: String
    var device: String
    var account: Account
    /// What the app took it for.
    var kind: String
    /// Other facts, like the device an install was for.
    var facts: [String] = []
    var message: String
    var details: String?
    /// The app's last log lines, if it keeps any.
    var log: [String] = []
    /// Of apps, devices, people and teams.
    var names: [String] = []

    var text: String {
        var lines = ["Preen problem report", "App: \(app)", "System: \(system)", "Device: \(device)", "Account: \(account.rawValue)",
                     "Problem: \(kind)"]
        lines += facts.map(clean)
        lines += ["Message: \(clean(message))"]
        if let details, !details.isEmpty { lines.append("Details: \(clean(details))") }
        if !log.isEmpty { lines += ["Log:"] + log.map(clean) }
        return lines.joined(separator: "\n")
    }

    private func clean(_ text: String) -> String { Self.redact(text, names: names) }

    /// The name of an enum case without its module and the text inside it:
    /// `apple(Preen.AppleIDError.Kind.network)` is `apple(network)`.
    static func label(of kind: some Any) -> String {
        String(describing: kind)
            .replacing(#/"(?:[^"\\]|\\.)*"/#, with: "…")
            .replacing(#/(?:\w+\.)+(?=\w)/#, with: "")
    }

    // MARK: Redaction

    static func redact(_ text: String, names: [String] = []) -> String {
        var text = removing(names, from: text)
        // Before the bundle ids, which an address looks like in part.
        text = replace(#"[\p{L}\p{N}._%+\-]+@[\p{L}\p{N}\-]+(?:\.[\p{L}\p{N}\-]+)+"#, in: text) { _ in "<email>" }
        text = replace(#"\b[a-z][a-z0-9+\-]*://[^\s"'<>”’»)]*"#, in: text) { address in
            let host = URLComponents(string: address)?.host ?? ""
            return host == "apple.com" || host.hasSuffix(".apple.com") ? "https://\(host)/…" : "<address>"
        }
        for (pattern, name) in files { text = replace(pattern, in: text) { _ in name } }
        // The team in front may be gone: log lines went through the Redactor
        // once, and it can be one of the names.
        text = replace(#"(?:(?<![\w@<\-.])|(?<=<(?:team|name)>\.))[A-Za-z0-9][\w\-]*(?:\.(?:[\w\-]+|\*))+"#, in: text, by: bundleIdentifier)
        for (pattern, name) in numbers { text = replace(pattern, in: text) { _ in name } }
        return Redactor.redact(text)
    }

    private static let extensions = "ipa|app|appex|p12|pem|cer|mobileprovision|dylib|framework|deb|bundle|zip|png|jpe?g|heic"

    private static let files = [
        (#"[“"'`‘«][^“”"'`‘’«»\n]*\.(?:\#(extensions))[”"'`’»]"#, "<file>"),
        // A folder's name may have spaces, and so may a file's up to its
        // extension.
        (#"(?<![\w<>/.:])~?/(?:[^/\n"'“”`]+/)+(?:[^/\n"'“”`]{0,80}?\.(?:\#(extensions))\b|[^\s"'“”`,;:)]*)"#, "<path>"),
        (#"[^\s/"'“”`(<]+\.(?:ipa|app|appex|p12|mobileprovision|dylib|deb)(?!\.?\w)"#, "<file>")
    ]

    private static let numbers = [
        (#"(?<=\bcertificate |\bserial )[0-9A-Fa-f]{4,}\b"#, "<serial>"),
        (#"(?<![A-Za-z0-9\-])(?=[A-Fa-f]*[0-9])[0-9A-Fa-f]{12,24}(?![A-Za-z0-9\-])"#, "<serial>"),
        (#"(?<![\w.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![\w.])"#, "<ip>"),
        (#"(?<![\w:])(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f:]*(?:%\w+)?"#, "<ip>"),
        (#"(?<![\w:])(?=[A-Fa-f]*[0-9])[0-9A-Fa-f]{1,4}::[0-9A-Fa-f:]*(?:%\w+)?"#, "<ip>")
    ]

    /// Apps are told by their bundle ids. Error domains, versions and Apple's
    /// own stay.
    private static func bundleIdentifier(_ text: String) -> String {
        var parts = text.split(separator: ".").map(String.init)
        var prefix = ""
        if let first = parts.first, first.wholeMatch(of: #/[A-Z0-9]{10}/#) != nil {
            prefix = "<team>."
            parts.removeFirst()
        }
        let isApple = parts.starts(with: ["com", "apple"]) || parts.suffix(2) == ["apple", "com"]
        let isVersion = parts.dropFirst().allSatisfy { Int($0) != nil }
        let isDomain = ["Swift", "Foundation"].contains(parts.first)
        guard let first = parts.first, !isApple, !isVersion, !isDomain else { return prefix + parts.joined(separator: ".") }
        let isReversed = ["com", "org", "net", "io", "de", "dev", "app", "co", "me", "tr", "xyz"].contains(first.lowercased())
        let isLong = parts.count > 2 && first.first?.isLetter == true
        return prefix + (isLong || isReversed || !prefix.isEmpty ? "<app>" : parts.joined(separator: "."))
    }

    private static func removing(_ names: [String], from text: String) -> String {
        let common = ["preen", "iphone", "ipad", "apple tv", "apple", "—"]
        let names = Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter { $0.count > 1 && !common.contains($0.lowercased()) }
        // A longer one may have a shorter one in it.
        return names.sorted { ($0.count, $0) > ($1.count, $1) }.reduce(text) { text, name in
            // A short name is also a part of ordinary text.
            let options: NSRegularExpression.Options = name.count > 3 ? [.caseInsensitive] : []
            return replace(#"(?<![\p{L}\p{N}])\#(NSRegularExpression.escapedPattern(for: name))(?![\p{L}\p{N}])"#,
                           options, in: text) { _ in "<name>" }
        }
    }

    private static func replace(_ pattern: String, _ options: NSRegularExpression.Options = [], in text: String,
                                by new: (String) -> String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        var result = text
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text), let place = Range(match.range, in: result) else { continue }
            result.replaceSubrange(place, with: new(String(text[range])))
        }
        return result
    }
}
