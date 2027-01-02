// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Why a job failed, as far as it decides what the user can do next. The
/// job's message has the rest.
enum JobProblem: String {
    case signInNeeded, signInRefused, appleUnavailable
    case download, deviceUnreachable
    /// The device has as many apps of a free account as iOS allows.
    case noPlace
    /// The certificate or its profile does not fit, or there is none.
    case certificate
    case other

    enum Action: Equatable {
        case signIn, findUpdate, tryAgain, openDevice, openCertificates
    }

    /// At most one, and only where the app has it already.
    var action: Action? {
        switch self {
        case .signInNeeded: .signIn
        case .signInRefused: .findUpdate
        case .appleUnavailable, .download, .deviceUnreachable: .tryAgain
        case .noPlace: .openDevice
        case .certificate: .openCertificates
        case .other: nil
        }
    }

    init(_ error: AppleIDError) {
        switch error.kind {
        case .signInNeeded, .wrongPassword, .wrongCode: self = .signInNeeded
        case .signInRefused: self = .signInRefused
        case .anisette, .network: self = .appleUnavailable
        case .locked, .appIDLimit, .appIDMissing, .certificateLimit, .distributionCertificateLimit, .other: self = .other
        }
    }

    /// From the words of the device or its connection.
    init(installError text: String) {
        let answers = ["returned from device", "verification failed", "operation failed", "malformed package"]
        if Self.isOutOfPlaces(text) {
            self = .noPlace
        } else {
            self = answers.contains { text.localizedCaseInsensitiveContains($0) } ? .other : .deviceUnreachable
        }
    }

    static func isOutOfPlaces(_ text: String) -> Bool {
        text.contains("maximum number of installed apps")
    }
}
