// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The one step that helps with a problem, where Preen has it already. Each
/// only opens something or tries again.
enum ProblemAction: Hashable, Sendable {
    /// Preen's page in iOS' settings, with the local network permission.
    case openSystemSettings
    case signIn
    case findUpdate
    /// Only where the view can repeat what failed.
    case tryAgain
    case openApps
    case openCertificates
    case openAppleTVs
}

extension PhoneProblem {
    /// Nil when nothing in Preen solves it, or when the message says it all.
    var action: ProblemAction? {
        switch kind {
        case .localNetworkDenied: .openSystemSettings
        case .signInNeeded, .appleTV(.otherAccount): .signIn
        case .apple(let kind): Self.action(for: kind)
        case .preenNotUpdated: .findUpdate
        case .device, .storage, .unexpected, .download, .appleTV(.notFound), .appleTV(.unreachable): .tryAgain
        case .noPlace: .openApps
        case .certificate(let problem): Self.action(for: problem)
        case .appleTV(.profilePlatform), .appleTV(.notInProfile): .openCertificates
        case .appleTV(.recordMissing), .appleTV(.pairingRejected): .openAppleTVs
        default: nil
        }
    }

    private static func action(for kind: AppleIDError.Kind) -> ProblemAction? {
        switch kind {
        case .signInNeeded, .wrongPassword, .wrongCode: .signIn
        case .signInRefused: .findUpdate
        case .anisette, .network, .other: .tryAgain
        case .locked, .appIDLimit, .appIDMissing, .certificateLimit, .distributionCertificateLimit: nil
        }
    }

    private static func action(for problem: CertificateProblem) -> ProblemAction? {
        switch problem {
        case .expired, .profileExpired, .missing, .notForApp, .notForCopy, .otherPhone: .openCertificates
        default: nil
        }
    }
}

extension PhoneModel {
    enum PreenSearch: Equatable {
        /// Its page is open now.
        case found
        /// Published, but not for this phone to install.
        case onlyOnMac(String)
        case upToDate
        case noAnswer
    }

    /// Leaves the problem and opens the page that solves it.
    func open(_ route: Route) {
        (incoming, installProblem) = (nil, nil)
        self.route = route
    }

    /// Looks for a new Preen and shows it. A sign-in the user is in the middle
    /// of ends only when there is one.
    func findPreenUpdate() async -> PreenSearch {
        let hasAnswer = await checkForPreen(isAsked: true)
        guard preenUpdate != nil, let preen = apps.first(where: \.isPreen) else {
            if let version = state?.publishedVersion, UpdateRules.isNewer(version, than: running.version) { return .onlyOnMac(version) }
            return hasAnswer ? .upToDate : .noAnswer
        }
        if sheet == .signIn { await cancelSignIn() }
        // The work that waited for the sign-in ends first.
        for _ in 0..<50 where isBusy { try? await Task.sleep(for: .milliseconds(100)) }
        open(.update(preen.id))
        return .found
    }
}
