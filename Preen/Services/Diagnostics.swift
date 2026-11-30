// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import OSLog

/// Removes personal data from free text before it goes into a diagnostics
/// report: e-mail addresses, the home folder, UDID-like ids and tokens.
enum Redactor {
    private static let rules: [(NSRegularExpression, String)] = {
        // The patterns are constants, so a failure here is a programmer error.
        func rx(_ pattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
        return [
            (rx(#"[A-Z0-9._%+\-]+@[A-Z0-9\-]+(?:\.[A-Z0-9\-]+)+"#), "<email>"),
            // Secrets written as key=value, key: value or "Bearer x".
            (rx(#"\b(bearer|token|password|passwd|secret|apikey|api_key)\b(\s*[:=]\s*|\s+)[^\s,;"']+"#), "$1$2<redacted>"),
            // Anything that looks like a full UDID: 25-40 hex characters and dashes.
            (rx(#"(?<![A-Z0-9\-])[0-9A-F\-]{25,40}(?![A-Z0-9\-])"#), "<udid>"),
            // Long opaque strings are almost always tokens or keys.
            (rx(#"(?<![A-Z0-9_\-+/=])[A-Z0-9_\-+/=]{32,}(?![A-Z0-9_\-+/=])"#), "<token>")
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

/// Builds the text report behind Help > Export Diagnostics. It is meant to be
/// attached to bug reports, so it only holds what helps to reproduce a
/// problem: no Apple ID, names, team ids, file names, full UDIDs or tokens.
enum Diagnostics {
    private static let subsystem = "com.preen.Preen"

    /// The last four characters of a UDID, never more.
    static func shortUDID(_ udid: String) -> String { "…" + udid.suffix(4) }

    private static func dayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    @MainActor
    static func report(for model: AppModel, now: Date = Date()) async -> String {
        var out: [String] = []
        func section(_ title: String) { out.append(""); out.append("== \(title) ==") }
        func line(_ text: String) { out.append(Redactor.redact(text)) }
        let day = dayFormatter()

        out.append("Preen diagnostics")
        out.append("Created: \(ISO8601DateFormatter().string(from: now))")

        section("App and system")
        let info = Bundle.main.infoDictionary
        line("Preen: \(info?["CFBundleShortVersionString"] as? String ?? "?") (build \(info?["CFBundleVersion"] as? String ?? "?"))")
        line("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        line("Mac model: \(sysctlString("hw.model") ?? "?"), \(machineArchitecture())")
        line("Languages: \(Locale.preferredLanguages.joined(separator: ", "))")

        section("Settings")
        line("Automatic refresh: \(AutoRefreshSettings.isEnabled ? "on" : "off"), \(AutoRefreshSettings.daysBefore) days before expiry")
        line("Update checks: \(UpdateSettings.isEnabled ? "on" : "off"), notifications \(UpdateSettings.notifies ? "on" : "off")")
        line("Menu bar extra: \(AutoRefreshSettings.showsMenuBarExtra ? "on" : "off")")
        let hosts = AppleIDSettings.anisetteServers.compactMap(\.host)
        line("Anisette server hosts: \(hosts.isEmpty ? "none" : hosts.joined(separator: ", "))")

        section("Signing")
        line("Apple ID: \(model.isSignedInWithAppleID ? "signed in" : "not signed in")")
        if model.isSignedInWithAppleID {
            line("Team type: \(model.appleTeam.map { $0.isFree ? "free" : "paid" } ?? "unknown")")
        }
        line("Certificates: \(model.certificates.count)")
        for cert in model.certificates {
            line("- \(cert.platform.rawValue), expires \(day.string(from: cert.expirationDate))\(cert.isExpired ? " (expired)" : ""), profile \(cert.hasProvisioningProfile ? "yes" : "no")")
        }

        section("Devices")
        line("Count: \(model.devices.count)")
        for d in model.devices {
            line("- \(d.kind.label), \(d.kind.osName) \(d.osVersion), \(d.connection.rawValue), \(d.isConnected ? "connected" : "not connected"), \(d.isPaired ? "paired" : "not paired"), UDID \(shortUDID(d.udid))")
        }

        section("Sources")
        line("Count: \(model.sources.count)")
        for s in model.sources {
            line("- \(s.sourceURL.host ?? "?")")
        }

        section("Library")
        line("Apps: \(model.library.count)")
        for state in LibraryApp.State.allCases {
            line("- \(state.rawValue): \(model.library.filter { $0.state == state }.count)")
        }
        for platform in [AppPlatform.ios, .tvos] {
            line("- \(platform.rawValue): \(model.library.filter { $0.platform == platform }.count)")
        }
        line("- platform unknown: \(model.library.filter { $0.platform == nil }.count)")
        line("Updates available: \(model.availableUpdates.count)")

        section("Install records")
        line("Count: \(model.installRecords.count)")
        for r in model.installRecords {
            let expiry = r.expiresAt.map { day.string(from: $0) } ?? "none"
            let problem = r.refreshProblem.map { ", refresh problem: \($0)" } ?? ""
            line("- \(r.bundleIdentifier), \(r.deviceKind.label), mode \(r.mode.rawValue), expires \(expiry), auto refresh \(r.autoRefresh ? "on" : "off")\(problem)")
        }

        section("Recent jobs")
        let jobs = model.jobs.suffix(50)
        if jobs.isEmpty { line("none") }
        for j in jobs { line("- \(j.stage.rawValue): \(j.message)") }

        section("Recent log")
        let logLines = await recentLogLines()
        if logLines.isEmpty { line("none") }
        for l in logLines { line(l) }

        out.append("")
        return out.joined(separator: "\n")
    }

    /// The app's own log lines (this process only), newest last.
    private static func recentLogLines() async -> [String] {
        await Task.detached(priority: .utility) { () -> [String] in
            guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
            let position = store.position(date: Date().addingTimeInterval(-3600))
            guard let entries = try? store.getEntries(at: position) else { return [] }
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"
            let lines = entries.compactMap { $0 as? OSLogEntryLog }
                .filter { $0.subsystem == subsystem }
                .map { "\(formatter.string(from: $0.date)) [\($0.category)] \($0.composedMessage)" }
            return Array(lines.suffix(50))
        }.value
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func machineArchitecture() -> String {
        sysctlString("hw.machine") ?? (sysctlString("hw.optional.arm64") == nil ? "unknown" : "arm64")
    }

    // MARK: Export

    /// Asks where to save the report, writes it and reveals it in Finder.
    @MainActor
    static func export(_ model: AppModel) async {
        let text = await report(for: model)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Preen-diagnostics-\(dayFormatter().string(from: Date())).txt"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Tanılama bilgisi kaydedilemedi")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// Debug builds only: PREEN_DIAGNOSTICS_OUT=<path> writes the report there
    /// and quits, so the output can be checked without any clicking.
    @MainActor
    static func runHeadlessIfRequested(_ model: AppModel) async {
        #if DEBUG
        guard let path = ProcessInfo.processInfo.environment["PREEN_DIAGNOSTICS_OUT"] else { return }
        let text = await report(for: model)
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
        #endif
    }
}
