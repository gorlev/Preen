// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A JSON string returned by the backend, taken over and freed, and turned
/// into readable log text.
struct BackendReply: CustomStringConvertible {
    let failed: Bool
    let description: String

    init(_ raw: UnsafeMutablePointer<CChar>?) {
        guard let raw else {
            failed = true
            description = "✗ the backend returned nothing"
            return
        }
        defer { preen_string_free(raw) }

        let text = String(cString: raw)
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) else {
            failed = true
            description = "✗ unreadable reply (\(text.utf8.count) bytes)"
            return
        }
        guard var object = json as? [String: Any] else {
            failed = false
            description = "✓\n" + Self.pretty(json)
            return
        }

        let error = object.removeValue(forKey: "error")
        let ok = object.removeValue(forKey: "ok") as? Bool
        failed = ok == false || (error != nil && !(error is NSNull))

        var lines = [failed ? "✗ \(error.map { "\($0)" } ?? "failed")" : "✓ ok"]
        if let attempts = object.removeValue(forKey: "attempts") as? [[String: Any]] {
            if attempts.isEmpty { lines.append("no attempts") }
            lines += attempts.flatMap(Self.describe(attempt:))
        }
        if !object.isEmpty {
            lines.append(Self.pretty(object))
        }
        description = lines.joined(separator: "\n")
    }

    private static func describe(attempt: [String: Any]) -> [String] {
        let stages = attempt["stages"] as? [[String: Any]] ?? []
        let passed = !stages.isEmpty && stages.allSatisfy { $0["ok"] as? Bool == true }
        let transport = attempt["transport"] as? String ?? "?"
        let source = attempt["source"] as? String ?? "?"
        return ["\(mark(passed)) \(transport) from \(source)"] + stages.map { stage in
            var line = "    \(mark(stage["ok"] as? Bool == true)) \(stage["name"] as? String ?? "?")"
            if let ms = stage["ms"] as? NSNumber { line += " (\(ms) ms)" }
            if let detail = stage["detail"] as? String, !detail.isEmpty { line += ": \(detail)" }
            return line
        }
    }

    private static func mark(_ ok: Bool) -> String { ok ? "✓" : "✗" }

    private static func pretty(_ value: Any) -> String {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: options) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }
}
