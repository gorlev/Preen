// SPDX-License-Identifier: GPL-3.0-or-later
import Observation
import UIKit

enum ProbeAction: String, CaseIterable, Identifiable {
    case interfaces
    case check
    case remoteCheck = "remote-check"
    case apps
    case profiles
    case installProfile = "install-profile"
    case installIPA = "install-ipa"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .interfaces: "List network interfaces"
        case .check: "Check connection"
        case .remoteCheck: "Check RemotePairing"
        case .apps: "List apps"
        case .profiles: "List profiles"
        case .installProfile: "Install test.mobileprovision"
        case .installIPA: "Install test.ipa"
        }
    }
}

/// Runs the actions one after another on its own queue: the backend calls
/// block for as long as the device takes.
@Observable
final class ProbeRunner {
    /// Read and written on the main thread only.
    private(set) var isRunning = false

    @ObservationIgnored private var started = false
    @ObservationIgnored private let queue = DispatchQueue(label: "com.preen.probe.work", qos: .userInitiated)

    private static let pairingFile = "pairing.plist"
    private static let remoteFile = "remote.plist"
    private static let profileFile = "test.mobileprovision"
    private static let ipaFile = "test.ipa"

    /// Handles the launch arguments: `--run a,b,c` runs those actions in order
    /// and prints PROBE DONE; `--exit` then ends the process.
    func start(arguments: [String]) {
        guard !started else { return }
        started = true

        let log = ProbeLog.shared
        log.write("Preen Probe started, iOS \(UIDevice.current.systemVersion)")
        for name in [Self.pairingFile, Self.profileFile, Self.ipaFile] {
            log.write("Documents/\(name): \(Self.path(name) == nil ? "missing" : "present")")
        }

        guard let flag = arguments.firstIndex(of: "--run") else { return }
        let list = arguments.indices.contains(flag + 1) ? arguments[flag + 1] : ""
        var actions: [ProbeAction] = []
        for name in list.split(separator: ",") {
            if let action = ProbeAction(rawValue: name.trimmingCharacters(in: .whitespaces)) {
                actions.append(action)
            } else {
                log.write("✗ unknown action: \(name)")
            }
        }
        run(actions, scripted: true, exitWhenDone: arguments.contains("--exit"))
    }

    func run(_ actions: [ProbeAction], scripted: Bool = false, exitWhenDone: Bool = false) {
        guard !isRunning else { return }
        isRunning = true
        // A locked screen would suspend the app in the middle of a call.
        UIApplication.shared.isIdleTimerDisabled = true
        queue.async {
            for action in actions {
                self.perform(action)
            }
            if scripted { ProbeLog.shared.write("PROBE DONE") }
            if exitWhenDone { exit(0) }
            DispatchQueue.main.async {
                self.isRunning = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    private func perform(_ action: ProbeAction) {
        let log = ProbeLog.shared
        log.write("== \(action.rawValue) ==")

        if action != .interfaces, !configure() { return }

        switch action {
        case .interfaces:
            report(preen_local_interfaces_json())
        case .check:
            report(preen_local_check_json())
        case .remoteCheck:
            guard let path = Self.path(Self.remoteFile) else {
                log.write("✗ Documents/\(Self.remoteFile) is missing")
                return
            }
            report(preen_local_remote_check_json(path))
        case .apps:
            report(preen_local_apps_json())
        case .profiles:
            report(preen_local_profiles_json())
        case .installProfile:
            guard let path = Self.path(Self.profileFile) else {
                log.write("✗ Documents/\(Self.profileFile) is missing")
                return
            }
            report(preen_local_install_profile(path))
        case .installIPA:
            guard let path = Self.path(Self.ipaFile) else {
                log.write("✗ Documents/\(Self.ipaFile) is missing")
                return
            }
            log.write("Starting install of \(Self.ipaFile). If it replaces this app, the process ends here.")
            report(preen_local_install_ipa(path))
        }
    }

    /// Points the backend at the pairing record. Only the path is passed on;
    /// the file is never read here.
    private func configure() -> Bool {
        guard let path = Self.path(Self.pairingFile) else {
            ProbeLog.shared.write("✗ Documents/\(Self.pairingFile) is missing")
            return false
        }
        let result = BackendReply(preen_local_configure(path))
        if result.failed {
            ProbeLog.shared.write("configure:\n" + result.description)
        }
        return !result.failed
    }

    private func report(_ raw: UnsafeMutablePointer<CChar>?) {
        ProbeLog.shared.write(BackendReply(raw).description)
    }

    private static func path(_ name: String) -> String? {
        let path = URL.documentsDirectory.appending(path: name).path(percentEncoded: false)
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }
}
