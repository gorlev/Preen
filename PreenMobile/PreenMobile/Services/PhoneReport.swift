// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit

extension PhoneModel {
    /// What the user can share about a problem, without personal data.
    func report(on problem: PhoneProblem) -> ProblemReport {
        ProblemReport(app: "PreenMobile \(running.version) (\(running.build))",
                      system: "\(UIDevice.current.systemName) \(systemVersion)", device: Self.deviceModel,
                      account: reportedAccount(for: problem), kind: ProblemReport.label(of: problem.kind),
                      message: problem.message, details: problem.details, names: reportedNames)
    }

    private func reportedAccount(for problem: PhoneProblem) -> ProblemReport.Account {
        if case .certificate = problem.kind { return .certificate }
        guard let account else { return .none }
        return account.teams.first { $0.id == account.teamID }?.isFree == false ? .paid : .free
    }

    /// Everything Preen knows by a name that a message may quote.
    private var reportedNames: [String] {
        var names = apps.flatMap { [$0.name, $0.record.deviceName] } + deviceApps.map(\.name)
        names += appleTVs.list.tvs.flatMap { [$0.name, $0.id] } + appleTVs.list.apps.map(\.name)
        names += certificates.flatMap { [$0.name, $0.commonName, $0.teamName ?? "", $0.serial] }
        if let account { names += [account.email, account.teamID] + account.teams.flatMap { [$0.name, $0.id] } }
        names += [incoming?.title, incoming?.name, state?.deviceName, state?.deviceUDID].compactMap { $0 }
        return names + [UIDevice.current.name]
    }

    /// Like "iPhone17,1".
    private static let deviceModel: String = {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()
}
