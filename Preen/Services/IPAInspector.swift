// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Reads basic app metadata from an .ipa (a zip archive) using the system `unzip`.
extension IPAInspector {
    static func inspect(_ ipaURL: URL) throws -> IPAMetadata {
        let entry = try infoPlistEntry(in: ipaURL)
        let data = try run(["-p", ipaURL.path, escapeWildcards(entry)])
        return try metadata(fromInfoPlist: data,
                            fallbackName: ipaURL.deletingPathExtension().lastPathComponent)
    }

    /// True when the app's code still has the App Store's encryption. Such an
    /// app only opens with its original signature. False when it cannot be told.
    static func isEncrypted(_ ipaURL: URL) -> Bool {
        guard let entry = try? infoPlistEntry(in: ipaURL),
              let data = try? run(["-p", ipaURL.path, escapeWildcards(entry)]),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let name = (plist as? [String: Any])?["CFBundleExecutable"] as? String else { return false }
        let executable = String(entry.dropLast("Info.plist".count)) + name

        // The load commands are at the start: stop reading there instead of
        // unpacking an executable of several hundred megabytes.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", ipaURL.path, escapeWildcards(executable)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        var head = Data()
        while true {
            switch encryption(ofExecutable: head) {
            case .known(let encrypted): return encrypted
            case .needs(let count):
                while head.count < count {
                    guard let chunk = try? pipe.fileHandleForReading.read(upToCount: count - head.count),
                          !chunk.isEmpty else { return false }
                    head.append(chunk)
                }
            }
        }
    }

    /// Locates the top-level `Payload/<App>.app/Info.plist` entry (ignores nested
    /// framework/plugin Info.plists).
    private static func infoPlistEntry(in ipaURL: URL) throws -> String {
        let (listing, status) = try output(of: ["-Z1", ipaURL.path])
        guard let text = String(data: listing, encoding: .utf8) else { throw IPAError.notReadable }
        let candidates = text.split(separator: "\n").map(String.init).filter(isTopLevelInfoPlist)
        guard let entry = candidates.sorted(by: { $0.count < $1.count }).first else {
            // Above 1, unzip could not read the archive at all.
            throw status > 1 ? IPAError.notReadable : IPAError.noAppBundle
        }
        return entry
    }

    /// `unzip` treats member names as wildcard patterns; bracket-quote the
    /// special characters so an app named e.g. "Foo [Beta].app" still matches.
    private static func escapeWildcards(_ entry: String) -> String {
        var out = ""
        for ch in entry {
            if ch == "[" || ch == "*" || ch == "?" { out += "[\(ch)]" } else { out.append(ch) }
        }
        return out
    }

    private static func run(_ arguments: [String]) throws -> Data { try output(of: arguments).data }

    private static func output(of arguments: [String]) throws -> (data: Data, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (data, process.terminationStatus)
    }
}
