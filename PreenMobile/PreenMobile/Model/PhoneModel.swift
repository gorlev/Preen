// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation
import UIKit

/// The app's state. Renewing is in `PhoneModel+Renewal.swift`, signing in in
/// `PhoneModel+SignIn.swift`.
@MainActor @Observable
final class PhoneModel {
    enum Phase: Equatable { case starting, notSetUp, ready }
    enum Activity: Equatable { case idle, reading, renewing, checking, installing }

    /// The sheet work is waiting behind.
    enum Sheet: String, Identifiable {
        case wifi, localNetwork, signIn
        /// Whether to make a signing certificate for the account.
        case createCertificate
        /// Pairing an Apple TV.
        case appleTV
        var id: String { rawValue }
    }

    struct Progress: Equatable {
        var done = 0
        var total: Int
        var current: String?
    }

    struct Summary: Equatable {
        var renewed: Int
        var failed: Int
        /// What ended the run before its first app or in the middle.
        var problem: PhoneProblem?
    }

    // Seen by the views
    var phase = Phase.starting
    /// Why a certificate from the Mac could not be taken.
    var certificateProblem: PhoneProblem?
    var activity = Activity.idle
    var apps: [ManagedApp] = []
    var state: LocalState?
    var statuses: [ManagedApp.ID: RenewalStatus] = [:]
    var progress: Progress?
    var summary: Summary?
    /// Why the dates could not be read, or an import failed.
    var problem: PhoneProblem?
    var sheet: Sheet?
    var signInState = AppleIDLoginState.idle
    /// Nil until looked at for the first time.
    var isOnWiFi: Bool?
    var interfaceReport = ""
    var check: Result<ConnectionCheck, PhoneProblem>?
    var remindersAllowed = false
    @ObservationIgnored var defaults = UserDefaults.standard
    var isStopping = false
    /// More new versions follow the one being installed.
    var isUpdatingMore = false
    /// The app the install sheet shows.
    var incoming: IncomingApp? {
        didSet { if incoming?.id != oldValue?.id { discardFile(of: oldValue) } }
    }
    /// The app being downloaded, signed and installed.
    var installation: Installation?
    /// Why the last install or removal failed, or a file could not be opened.
    var installProblem: PhoneProblem?
    /// The version Preen has updated itself to just before this start.
    var updatedPreen: String?
    /// The user's own, each with a profile.
    var certificates: [PhoneCertificate] = []
    /// What a notification asked for; the views set it back to nil.
    var route: Route?
    let sources: SourcesModel

    // Used by the extensions
    let store: PhoneStore
    let backend: any PhoneBackend
    let reminders: any ReminderScheduling
    let ownBundleIdentifier: String
    let now: @Sendable () -> Date
    let isLocalNetworkDenied: @Sendable () async -> Bool
    let tools: InstallTools
    let certificateStore: CertificateStore
    let appleTVs: AppleTVModel
    let systemVersion: String
    let running: PhoneAppRelease
    let newestPreen: @Sendable () async -> PublishedPreen?
    /// Checks the signature of a new Preen. Blocking.
    let isPreenGenuine: @Sendable (_ file: URL, _ signature: String) -> Bool
    /// Leaves the app, so that iOS can replace it.
    let quit: @MainActor () async -> Void
    /// What this phone listed last; empty before the first time.
    var deviceApps: [DeviceApp] = []
    /// The part of an install that can be cut short.
    @ObservationIgnored var download: Task<Void, Error>?
    /// Set when the app came to the front during a refresh.
    @ObservationIgnored var cameBack = false
    @ObservationIgnored var isConfigured = false
    @ObservationIgnored var hasSession = false
    /// Extends apps on Apple TVs after this phone's own.
    var appleTVRenewal: Task<Void, Never>?
    /// No other app is begun after it.
    @ObservationIgnored var appleTVTimeLimit = Duration.seconds(25)
    /// Waits for Preen to be ready.
    @ObservationIgnored var isRenewalRequested = false
    @ObservationIgnored var sheetWaiter: CheckedContinuation<Bool, Never>?
    @ObservationIgnored var loginWatcher: Task<Void, Never>?

    init(store: PhoneStore = .standard, backend: any PhoneBackend, reminders: any ReminderScheduling,
         sources: SourcesModel? = nil,
         ownBundleIdentifier: String = Bundle.main.bundleIdentifier ?? "",
         now: @escaping @Sendable () -> Date = { Date() },
         isLocalNetworkDenied: @escaping @Sendable () async -> Bool = { false },
         tools: InstallTools = .live, systemVersion: String? = nil, passwords: PasswordStore = PasswordStore(),
         running: PhoneAppRelease = .running, newestPreen: @escaping @Sendable () async -> PublishedPreen? = { nil },
         isPreenGenuine: @escaping @Sendable (URL, String) -> Bool = { PhoneAppFeed.isSigned($0, by: $1) },
         appleTVs: AppleTVModel? = nil, quit: @escaping @MainActor () async -> Void = {}) {
        self.store = store
        self.backend = backend
        self.reminders = reminders
        self.sources = sources ?? SourcesModel(root: store.root)
        self.ownBundleIdentifier = ownBundleIdentifier
        self.now = now
        self.isLocalNetworkDenied = isLocalNetworkDenied
        self.tools = tools
        self.running = running
        self.newestPreen = newestPreen
        self.isPreenGenuine = isPreenGenuine
        self.quit = quit
        certificateStore = CertificateStore(store: store, passwords: passwords)
        self.appleTVs = appleTVs ?? AppleTVModel(store: store, backend: LiveAppleTVBackend(storage: store.appleTVs))
        self.systemVersion = systemVersion ?? UIDevice.current.systemVersion
    }

    var account: PhoneTransfer.Account? { state?.account }
    var isBusy: Bool { activity != .idle }
    var renewableApps: [ManagedApp] { RenewalRules.byUrgency(apps.filter(\.isRenewable)) }
    var macOnlyApps: [ManagedApp] { RenewalRules.byUrgency(apps.filter { !$0.isRenewable }) }

    // MARK: Coming to the front

    /// Imports what the Mac left and reads the dates again.
    func activate() async {
        guard !isBusy else {
            cameBack = true
            return
        }
        await importAndLoad()
        InstallFolder.removeOld()
        remindersAllowed = await reminders.isAllowed()
        await updateWiFi()
        guard phase == .ready, !isBusy else { return }
        await refresh()
        if let certificateProblem { problem = certificateProblem }
    }

    /// While the setup screen is open, looks for the Mac's files.
    func waitForTransfer() async {
        while phase == .notSetUp, (try? await Task.sleep(for: .seconds(2))) != nil {
            if store.hasTransfer { await activate() }
        }
    }

    func followNetwork(_ changes: AsyncStream<Void>) async {
        for await _ in changes { await updateWiFi() }
    }

    private func importAndLoad() async {
        var imported: LocalState?
        var replaced: [PhoneCertificate.ID: PhoneCertificate.ID] = [:]
        do {
            certificateProblem = nil
            if let sent = store.waitingTransfer { replaced = await takeCertificates(from: sent) }
            imported = try store.importTransfer()
            if imported != nil { (isConfigured, hasSession, problem) = (false, false, nil) }
        } catch {
            problem = .from(error)
        }
        guard var state = imported ?? state ?? store.load(), store.exists(store.pairing) else {
            phase = .notSetUp
            return
        }
        if case .certificate(let old) = state.lastSigner, let new = replaced[old] {
            state.lastSigner = .certificate(new)
            try? store.save(state)
        }
        self.state = state
        if imported != nil || apps.isEmpty {
            certificates = certificateStore.load()
            apps = managedApps(from: state.records)
            await updateReminders()
        }
        await finishPreenInstall()
        if phase != .ready { appleTVs.load() }
        // A file that started Preen may have been read before all this.
        if phase != .ready, var app = incoming {
            app.signer = nil
            incoming = completed(app)
        }
        phase = .ready
        tidyIcons()
    }

    /// The apps as recorded, before this phone was asked.
    func managedApps(from records: [InstallRecord]) -> [ManagedApp] {
        records.map {
            ManagedApp(record: $0, applicationIdentifier: $0.applicationIdentifier, version: $0.installedVersion,
                       isPreen: $0.bundleIdentifier == ownBundleIdentifier)
                .signed(by: certificates).compared(with: state?.account)
        }
    }

    // MARK: Reading this phone

    /// Reads the installed apps and profiles, when Wi-Fi allows it.
    func refresh() async {
        guard !isBusy, phase == .ready else { return }
        activity = .reading
        defer { activity = .idle }
        await updateWiFi()
        guard isOnWiFi == true else { return }
        do {
            cameBack = false
            do { try await readPhone() } catch where cameBack {
                // The first connection fails while iOS asks for the Local
                // Network permission; answering brings the app to the front.
                try await readPhone()
            }
            problem = nil
        } catch {
            problem = await explained(error)
        }
    }

    func readPhone() async throws {
        try await configureIfNeeded()
        let installed = try await backend.installedApps()
        let profiles = try await backend.profiles()
        try await take(installed, profiles)
    }

    /// Brings the list up to date with what this phone answered.
    func take(_ installed: [DeviceApp], _ profiles: [InstalledProfile]) async throws {
        guard var state else { return }
        let installed = installed.map { app in
            var app = app
            let noted = state.records.first { $0.bundleIdentifier == app.bundleIdentifier }?.applicationIdentifier
            app.applicationIdentifier = AppCopies.profileIdentifier(listed: app.applicationIdentifier, noted: noted,
                                                                    bundleIdentifier: app.bundleIdentifier)
            return app
        }
        deviceApps = installed
        if let preen = recordOfPreen(in: installed, profiles, state) { state.records.append(preen) }
        let confirmed = WebInstallRules.settle(&state, installed: installed, profiles: profiles,
                                               ownBundleIdentifier: ownBundleIdentifier, now: now())
        apps = RenewalRules.apps(from: state.records, installed: installed, profiles: profiles,
                                 certificates: certificates, account: state.account,
                                 ownBundleIdentifier: ownBundleIdentifier)
        // iOS may still be installing it.
        let coming = Set((state.webInstalls ?? []).map(\.record.bundleIdentifier)).subtracting(apps.map(\.record.bundleIdentifier))
        apps += managedApps(from: state.records.filter { coming.contains($0.bundleIdentifier) })
        state.records = apps.map(\.record)
        state.checkedAt = now()
        self.state = state
        // First, so that no confirmed install is forgotten before the Mac can hear of it.
        if !confirmed.isEmpty { try tellMac(of: state.records.filter { confirmed.contains($0.bundleIdentifier) }) }
        try store.save(state)
        updateIncoming()
        await updateReminders()
    }

    func configureIfNeeded() async throws {
        guard !isConfigured else { return }
        try await backend.configure(pairing: store.pairing, appleID: store.appleID)
        isConfigured = true
    }

    /// A refused Local Network permission looks like any failed connection.
    func explained(_ error: Error) async -> PhoneProblem {
        let problem = PhoneProblem.from(error)
        guard [.device, .appleTV(.notFound), .appleTV(.unreachable)].contains(problem.kind), await isLocalNetworkDenied() else { return problem }
        return PhoneProblem(.localNetworkDenied, details: problem.details)
    }

    // MARK: Wi-Fi

    func updateWiFi() async {
        let interfaces = (try? await backend.interfaces()) ?? []
        interfaceReport = NetworkGate.describe(interfaces)
        isOnWiFi = NetworkGate.isOnWiFi(interfaces)
        if isOnWiFi == true, sheet == .wifi { closeSheet(true) }
    }

    /// While the Wi-Fi sheet is open: the address may come a moment after the
    /// network change.
    func waitForWiFi() async {
        while (try? await Task.sleep(for: .seconds(2))) != nil { await updateWiFi() }
    }

    /// Returns when the phone is on Wi-Fi; throws when the user gives up.
    func requireWiFi() async throws {
        await updateWiFi()
        guard isOnWiFi != true else { return }
        guard await present(.wifi) else { throw PhoneProblem(.noWiFi) }
    }

    func checkConnection() async {
        guard !isBusy else { return }
        activity = .checking
        defer { activity = .idle }
        check = nil
        await updateWiFi()
        guard isOnWiFi == true else {
            check = .failure(PhoneProblem(.noWiFi, details: interfaceReport))
            return
        }
        do {
            try await configureIfNeeded()
            check = .success(try await backend.checkConnection())
        } catch {
            check = .failure(await explained(error))
        }
    }

    // MARK: Sheets

    /// Shows a sheet and waits until its task is done (true) or it is closed.
    func present(_ sheet: Sheet) async -> Bool {
        closeSheet(false)
        self.sheet = sheet
        return await withCheckedContinuation { sheetWaiter = $0 }
    }

    func closeSheet(_ isDone: Bool) {
        sheet = nil
        let waiter = sheetWaiter
        sheetWaiter = nil
        waiter?.resume(returning: isDone)
    }

    // MARK: Reminders

    func setReminders(_ enabled: Bool) async {
        remindersAllowed = enabled ? await reminders.requestPermission() : await reminders.isAllowed()
        state?.remindersEnabled = enabled
        if let state { try? store.save(state) }
        await updateReminders()
    }

    var remindersOn: Bool { remindersAllowed && (state?.remindersEnabled == true || wantsReminders) }

    /// The welcome comes before the setup, when there is nowhere to keep the
    /// choice yet; the first list of apps takes it over.
    func turnOnRemindersFromWelcome() async {
        if state != nil { return await setReminders(true) }
        remindersAllowed = await reminders.requestPermission()
        wantsReminders = remindersAllowed
    }

    private var wantsReminders: Bool {
        get { defaults.bool(forKey: "preen.wantsReminders") }
        set { defaults.set(newValue, forKey: "preen.wantsReminders") }
    }

    func updateReminders() async {
        if state != nil, wantsReminders {
            wantsReminders = false
            if state?.remindersEnabled == nil {
                state?.remindersEnabled = true
                if let state { try? store.save(state) }
            }
        }
        let isOn = state?.remindersEnabled == true
        await reminders.schedule(isOn ? ExpiryReminders.plan(for: apps, now: now())
            + ExpiryReminders.plan(for: appleTVs.list.apps, account: account, now: now()) : [])
    }

    // MARK: Removing

    /// Forgets the pairing record, the session, the certificates and the list.
    /// The apps stay.
    func removeData() async {
        guard !isBusy else { return }
        await backend.logout()
        do {
            try await appleTVs.removeEverything()
            try certificateStore.removeEverything()
            try store.removeEverything()
        } catch {
            problem = .from(error)
            return
        }
        sources.removeEverything()
        (state, apps, statuses, summary, problem, check) = (nil, [], [:], nil, nil, nil)
        (deviceApps, incoming, installProblem, certificates) = ([], nil, nil, [])
        (isConfigured, hasSession) = (false, false)
        await reminders.schedule([])
        phase = .notSetUp
    }
}
