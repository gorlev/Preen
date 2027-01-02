// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The Apple ID session. The password goes to the backend for one sign-in and
/// is kept nowhere.
extension PhoneModel {
    /// Returns with a working session: the one there is, the stored one, or
    /// one from the sign-in sheet. Work nobody is waiting for does not ask.
    func requireSession(asking: Bool = true) async throws {
        guard !hasSession else { return }
        try await configureIfNeeded()
        if let session = try await backend.restoreSession() {
            use(session)
        } else {
            guard asking else { throw PhoneProblem(.signInNeeded) }
            try await askToSignIn()
        }
    }

    func askToSignIn() async throws {
        await backend.cancelLogin()
        signInState = .idle
        guard await present(.signIn) else { throw PhoneProblem(.signInNeeded) }
    }

    /// From Settings, with no work waiting.
    func openSignIn() async {
        guard !isBusy else { return }
        do {
            try await configureIfNeeded()
            try await askToSignIn()
        } catch {
            let problem = PhoneProblem.from(error)
            if problem.kind != .signInNeeded { self.problem = problem }
        }
    }

    /// The team new apps are signed by; apps that are installed keep theirs.
    func use(team id: String) {
        guard state?.account?.teams.contains(where: { $0.id == id }) == true else { return }
        state?.account?.teamID = id
        if let state { try? store.save(state) }
        updateIncoming()
    }

    /// Certificate and profile for an app. An account that none of this
    /// phone's keys has a certificate of gets one once the user agrees.
    func provisionMakingCertificate(_ request: ProfileRequest) async throws -> AppProvision {
        do {
            return try await withSession { try await backend.provision(request) }
        } catch let problem as PhoneProblem where problem.kind == .certificateMissing {
            guard await present(.createCertificate), !isStopping else { throw PhoneProblem(.cancelled) }
            do {
                try await withSession { try await backend.createCertificate(teamID: request.teamID) }
            } catch let problem as PhoneProblem where problem.kind == .apple(.certificateLimit) {
                throw PhoneProblem(.certificateElsewhere, details: problem.details)
            }
            return try await withSession { try await backend.provision(request) }
        }
    }

    func signIn(email: String, password: String) async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        signInState = .loggingIn
        do {
            try await backend.startLogin(email: email, password: password)
            watchLogin()
        } catch {
            signInState = .failed(Self.loginError(error))
        }
    }

    func submitCode(_ code: String) async {
        signInState = .loggingIn
        do { try await backend.submitCode(code) } catch { signInState = .failed(Self.loginError(error)) }
    }

    func requestSMS(_ number: AppleSMSNumber) async {
        do { try await backend.requestSMS(numberID: number.id) } catch { signInState = .failed(Self.loginError(error)) }
    }

    func cancelSignIn() async {
        loginWatcher?.cancel()
        signInState = .idle
        closeSheet(false)
        await backend.cancelLogin()
    }

    private func watchLogin() {
        loginWatcher?.cancel()
        loginWatcher = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let state = await self.backend.loginState()
                guard !Task.isCancelled else { return }
                if case .loggedIn(let email, let teams) = state {
                    self.use(AppleSession(email: email, teams: teams))
                    self.signInState = .idle
                    self.closeSheet(true)
                    return
                }
                if state != self.signInState { self.signInState = state }
                if case .failed = state { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func use(_ session: AppleSession) {
        hasSession = true
        let known = state?.account?.teamID
        let team = session.teams.first { $0.id == known } ?? session.teams.first
        state?.account = PhoneTransfer.Account(email: session.email, teamID: team?.id ?? known ?? "",
                                               teams: session.teams, hasSession: true)
        if let state { try? store.save(state) }
        apps = apps.map { $0.compared(with: state?.account) }
        updateIncoming()
        Task { await updateReminders() }
    }

    private static func loginError(_ error: Error) -> AppleIDError {
        if let error = error as? AppleIDError { return error }
        let problem = PhoneProblem.from(error)
        if case .apple(let kind) = problem.kind { return AppleIDError(kind: kind, message: problem.details ?? "") }
        return AppleIDError(kind: .other, message: problem.details ?? "")
    }
}
