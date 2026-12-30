// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Settings for Apple ID signing, stored in UserDefaults.
enum AppleIDSettings {
    static let emailKey = "preen.appleID.email"
    static let teamKey = "preen.appleID.team"
    static let paidTeamsKey = "preen.appleID.paidTeams"
    static let anisetteKey = "preen.appleID.anisetteServer"

    /// Remote anisette servers tried in order when the Mac cannot produce
    /// anisette data itself. They see the IP address and a random device id,
    /// never the Apple ID, password, code or session.
    static let defaultAnisetteServers = [
        "https://ani.iloader.app",
        "https://mac-ani.jkcoxson.com"
    ]

    /// The user's server first (if any), then the defaults.
    static var anisetteServers: [URL] {
        let custom = UserDefaults.standard.string(forKey: anisetteKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let list = (custom.isEmpty ? [] : [custom]) + defaultAnisetteServers
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }.compactMap(URL.init(string:))
    }

    static var storageDirectory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preen/AppleID", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }
}

/// Apple ID signing: signing in (with two-factor codes), keeping the session
/// for background refreshes, and turning an install into a certificate and
/// profile from Apple.
extension AppModel {

    var isSignedInWithAppleID: Bool { appleEmail != nil }

    var appleTeam: AppleTeam? {
        appleTeams.first { $0.id == appleTeamID } ?? appleTeams.first
    }

    /// The team Apple ID signing uses. Known from the last sign-in even before
    /// this launch has signed in, unlike the rest of `appleTeam`.
    var appleSigningTeamID: String? {
        appleTeam?.id ?? (isSignedInWithAppleID ? appleTeamID : nil)
    }

    /// Whether that team is a free one, also known before this launch has
    /// signed in. Nil until a sign-in has told.
    var appleTeamIsFree: Bool? {
        if let team = appleTeam { return team.isFree }
        guard let id = appleSigningTeamID, let paid = applePaidTeamIDs else { return nil }
        return !paid.contains(id)
    }

    /// Call once at launch.
    func configureAppleID() {
        AppleIDService.configure(storageDirectory: AppleIDSettings.storageDirectory,
                                 anisetteServers: AppleIDSettings.anisetteServers)
    }

    // MARK: Signing in

    /// Starts signing in. Progress, the two-factor step and the result appear
    /// in `appleLoginState`; the password is saved to the Keychain only after
    /// Apple accepts it.
    func signInWithAppleID(email: String, password: String) {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingApplePassword = password
        do {
            try AppleIDService.startLogin(email: email, password: password)
            appleLoginState = .loggingIn
            watchAppleLogin(email: email)
        } catch {
            appleLoginState = .failed(Self.appleError(error))
        }
    }

    func submitAppleCode(_ code: String) {
        do { try AppleIDService.submitCode(code) } catch {
            appleLoginState = .failed(Self.appleError(error))
        }
    }

    func requestAppleSMS(numberID: Int) {
        do { try AppleIDService.requestSMS(numberID: numberID) } catch {
            appleLoginState = .failed(Self.appleError(error))
        }
    }

    func cancelAppleLogin() {
        AppleIDService.cancelLogin()
        appleLoginWatcher?.cancel()
        appleLoginWatcher = nil
        pendingApplePassword = nil
        appleCodeNeeded = false
        appleLoginState = .idle
    }

    func signOutOfAppleID() {
        if let email = appleEmail { AppleIDKeychain.deletePassword(for: email) }
        AppleIDService.logout()
        appleLoginWatcher?.cancel()
        appleLoginWatcher = nil
        appleEmail = nil
        appleTeamID = nil
        applePaidTeamIDs = nil
        appleTeams = []
        appleUsage = nil
        appleUsageProblem = nil
        appleLoginState = .idle
    }

    /// Polls the backend until signing in ends, and asks for the window's
    /// attention when Apple wants a code.
    private func watchAppleLogin(email: String) {
        appleLoginWatcher?.cancel()
        appleLoginWatcher = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let state = await Task.detached { AppleIDService.loginState() }.value
                if state != self.appleLoginState { self.appleLoginState = state }
                switch state {
                case .needsCode:
                    if !self.appleCodeNeeded {
                        self.appleCodeNeeded = true
                        self.notifyAppleCodeNeeded()
                    }
                case .loggedIn(let signedInEmail, let teams):
                    self.finishAppleLogin(email: signedInEmail.isEmpty ? email : signedInEmail, teams: teams)
                    return
                case .failed, .idle:
                    self.pendingApplePassword = nil
                    self.appleCodeNeeded = false
                    return
                case .loggingIn:
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func finishAppleLogin(email: String, teams: [AppleTeam]) {
        if let password = pendingApplePassword {
            try? AppleIDKeychain.setPassword(password, for: email)
        }
        pendingApplePassword = nil
        appleCodeNeeded = false
        appleEmail = email
        appleTeams = teams
        applePaidTeamIDs = teams.filter { !$0.isFree }.map(\.id)
        if appleTeamID == nil || !teams.contains(where: { $0.id == appleTeamID }) {
            appleTeamID = teams.first?.id
        }
        refreshAppleUsage()
        Task { await refreshDueInstalls() }
    }

    /// Makes sure there is a live session, signing in again with the saved
    /// password when needed. When Apple asks for a code, the sign-in sheet
    /// opens and this waits (up to ten minutes) for the user to enter it.
    func ensureAppleSession() async throws -> String {
        if case .loggedIn = appleLoginState, let team = appleTeam { return team.id }
        guard let email = appleEmail, let password = try AppleIDKeychain.password(for: email) else {
            throw AppleIDError(kind: .other, code: nil,
                               message: String(localized: "Apple ID ile giriş yapılmamış."))
        }
        if case .loggingIn = appleLoginState {} else if case .needsCode = appleLoginState {} else {
            signInWithAppleID(email: email, password: password)
        }
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            switch appleLoginState {
            case .loggedIn:
                if let team = appleTeam { return team.id }
                throw AppleIDError(kind: .other, code: nil,
                                   message: String(localized: "Bu Apple ID'de geliştirici takımı bulunamadı."))
            case .failed(let error):
                throw error
            case .idle:
                throw CancellationError()
            case .loggingIn, .needsCode:
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        throw AppleIDError(kind: .other, code: nil,
                           message: String(localized: "Doğrulama kodu zamanında girilmedi."))
    }

    // MARK: Account details

    /// Asks Apple for the account's details again. Those already shown stay
    /// when it fails.
    func refreshAppleUsage() {
        guard persistsRecords, let teamID = appleTeam?.id else { return }
        appleUsageProblem = nil
        Task {
            let result = await Task.detached { Result { try AppleIDService.usage(teamID: teamID) } }.value
            // Another team was chosen, or the account signed out, meanwhile.
            guard teamID == appleTeam?.id else { return }
            switch result {
            case .success(let usage):
                appleUsage = usage
                appleUsageProblem = nil
            case .failure(let error):
                appleUsageProblem = describe(error)
            }
        }
    }

    /// Reports a sign-in that failed as the reason there are no details.
    func showAppleSignInProblem() -> Bool {
        guard case .failed(let error) = appleLoginState else { return false }
        appleUsageProblem = describe(error)
        return true
    }

    /// For the account page. A new launch has no session with Apple until
    /// something needs one, so this signs in first; signing in loads the
    /// details. A sign-in that failed is only repeated when the user asks.
    func loadAppleUsage(retry: Bool = false) async {
        guard persistsRecords else { return }
        if case .loggedIn = appleLoginState, appleTeam != nil { return refreshAppleUsage() }
        if !retry, showAppleSignInProblem() { return }
        appleUsageProblem = nil
        do {
            _ = try await ensureAppleSession()
        } catch is CancellationError {
            appleUsageProblem = String(localized: "Apple ID girişi tamamlanmadı.")
        } catch {
            appleUsageProblem = describe(error)
        }
    }

    func revokeAppleCertificate(_ certificate: AppleCertificateInfo) async throws {
        guard let teamID = appleTeam?.id else { return }
        try await Task.detached { try AppleIDService.revokeCertificate(teamID: teamID, serial: certificate.id) }.value
        refreshAppleUsage()
    }

    // MARK: Provisioning

    /// Gets a certificate and profile from Apple for this app and device.
    /// With `existingAppID` the bundle id stays as it is and the profile is for
    /// that App ID, so the app replaces a copy signed under it.
    func appleProvisioning(for device: Device, bundleIdentifier: String, existingAppID: String? = nil,
                           appName: String, capabilities: [BundleCapabilities] = []) async throws -> AppleProvisioning {
        let teamID = try await ensureAppleSession()
        let result = try await Task.detached(priority: .userInitiated) {
            try AppleIDService.provision(teamID: teamID, deviceUDID: device.udid, deviceName: device.name,
                                         deviceKind: device.kind, bundleIdentifier: bundleIdentifier,
                                         existingAppID: existingAppID,
                                         appName: appName, capabilities: capabilities)
        }.value
        refreshAppleUsage()
        return result
    }

    static func appleError(_ error: Error) -> AppleIDError {
        if let appleError = error as? AppleIDError { return appleError }
        return AppleIDError(kind: .other, code: nil, message: describe(error))
    }
}
