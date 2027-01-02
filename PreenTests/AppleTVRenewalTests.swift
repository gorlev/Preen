// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Answers for an Apple TV and for Apple, from memory.
private final class FakeProfiles: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String] = []
    private var listings = 0

    var apps: [DeviceApp] = []
    /// From this request for the apps on, the Apple TV no longer answers.
    var sleepsAfter = Int.max
    var refusal = "was not found on the local network"
    var renewed: Result<RenewedProfile, Error>
    var installError: Error?
    var shown: [InstalledProfile] = []

    init(_ renewed: RenewedProfile) { self.renewed = .success(renewed) }

    var log: [String] { lock.withLock { calls } }

    private func note(_ call: String) { lock.withLock { calls.append(call) } }

    var backend: ProfileRenewalBackend {
        ProfileRenewalBackend(
            apps: { _ in
                let count = self.lock.withLock { self.listings += 1; return self.listings }
                self.note("apps")
                guard count <= self.sleepsAfter else { throw DeviceServiceError.backend(self.refusal) }
                return self.apps
            },
            renewProfile: { request in
                self.note("apple \(request.teamID) \(request.deviceKind.rawValue)")
                return try self.renewed.get()
            },
            install: { file, _ in
                self.note("install \(file.lastPathComponent)")
                if let error = self.installError { throw error }
            },
            profiles: { _ in
                self.note("profiles")
                return self.shown
            },
            pause: .zero)
    }
}

/// Renewing Apple TV apps on the Mac: with a profile, or by installing again.
@Suite("Apple TV renewal")
@MainActor
struct AppleTVRenewalTests {
    private static let team = Fixtures.teamID
    private static let bundleID = "com.example.tv.\(team)"
    private static let identifier = "\(team).\(bundleID)"
    private let later = Date(timeIntervalSinceReferenceDate: 2_000_000_000)
    private let fake: FakeProfiles

    init() {
        fake = FakeProfiles(RenewedProfile(fileURL: URL(fileURLWithPath: "/p/app"), applicationIdentifier: Self.identifier,
                                           certificateSerials: ["AB12"], expiresAt: later))
        fake.apps = [installed(Self.identifier)]
        fake.shown = [InstalledProfile(applicationIdentifier: Self.identifier, expiresAt: later, certificateSerials: ["AB12"])]
    }

    private func installed(_ identifier: String) -> DeviceApp {
        DeviceApp(bundleIdentifier: Self.bundleID, name: "TV", version: "1.0", build: "1", isSideloaded: true,
                  applicationIdentifier: identifier)
    }

    /// Signed in, with the app on a connected Apple TV. Its file is missing, so
    /// an attempt to install it again fails with `reinstalls`.
    private func makeModel(_ change: (inout InstallRecord) -> Void = { _ in }, library version: String? = "1.0",
                           kind: Device.Kind = .appletv) -> AppModel {
        let app = Fixtures.libraryApp("TV", bundleID: "com.example.tv", version: version ?? "1.0", platform: .tvos)
        var record = Fixtures.installRecord(app, udid: "TV", mode: .appleID)
        (record.deviceKind, record.bundleIdentifier, record.deviceName) = (kind, Self.bundleID, "Salon")
        (record.applicationIdentifier, record.certificateSerial, record.installedVersion) = (Self.identifier, "00:ab:12", "1.0")
        change(&record)
        let model = AppModel(library: version == nil ? [] : [app])
        model.installRecords = [record]
        model.devices = [Device(name: "Salon", kind: kind, osVersion: "26.0", udid: "TV", connection: .wireless,
                                isPaired: true, isConnected: true)]
        model.appleEmail = "user@example.com"
        model.appleTeams = [AppleTeam(id: Self.team, name: "Free", isFree: true)]
        model.appleLoginState = .loggedIn(email: "user@example.com", teams: model.appleTeams)
        model.profileRenewal = fake.backend
        return model
    }

    /// Runs the renewal and returns its finished job.
    private func renew(_ model: AppModel, manual: Bool = true) async throws -> InstallJob {
        #expect(model.refresh(model.installRecords[0], manual: manual) == nil)
        let job = try #require(model.jobs.first)
        for _ in 0..<500 where !job.isFinished { try await Task.sleep(for: .milliseconds(10)) }
        #expect(job.isFinished)
        return job
    }

    private var reinstalls: String { String(localized: "IPA dosyası artık kütüphanede yok.") }

    @Test("A new profile alone renews the app", arguments: [true, false])
    func profileAlone(manual: Bool) async throws {
        // Not even the file is needed.
        let model = makeModel(library: nil)
        let job = try await renew(model, manual: manual)
        #expect(job.stage == .done && job.keptInstalledCopy && job.isAutomatic == !manual)
        #expect(model.installRecords[0].expiresAt == later)
        #expect(fake.log == ["apps", "apple \(Self.team) appletv", "install app", "profiles"])
    }

    @Test("The record takes the date the Apple TV shows")
    func deviceDate() async throws {
        let shown = later.addingTimeInterval(-30)
        fake.shown[0].expiresAt = shown
        let model = makeModel()
        _ = try await renew(model)
        #expect(model.installRecords[0].expiresAt == shown)
    }

    @Test("Profiles of extensions go first and have to arrive")
    func extensions() async throws {
        var profile = try fake.renewed.get()
        profile.extensions = [ExtensionProfile(bundleIdentifier: "\(Self.bundleID).shelf", fileURL: URL(fileURLWithPath: "/p/shelf"),
                                               applicationIdentifier: "\(Self.identifier).shelf", certificateSerials: ["AB12"])]
        fake.renewed = .success(profile)
        let job = try await renew(makeModel())
        #expect(fake.log.suffix(3) == ["install shelf", "install app", "profiles"] && job.message == reinstalls)
    }

    @Test("What is not known or does not fit is installed again")
    func fallsBack() async throws {
        func reinstalled(_ change: (FakeProfiles) throws -> Void) async throws -> [String] {
            let fake = FakeProfiles(try self.fake.renewed.get())
            (fake.apps, fake.shown) = (self.fake.apps, self.fake.shown)
            try change(fake)
            let model = makeModel()
            let before = model.installRecords[0].expiresAt
            model.profileRenewal = fake.backend
            let job = try await renew(model)
            #expect(job.stage == .failed && job.message == reinstalls && model.installRecords[0].expiresAt == before)
            return fake.log
        }
        func changed(_ change: (inout RenewedProfile) -> Void) throws -> Result<RenewedProfile, Error> {
            var profile = try self.fake.renewed.get()
            change(&profile)
            return .success(profile)
        }
        // Another copy on the Apple TV: Apple is not asked.
        #expect(try await reinstalled { $0.apps = [installed("\(Self.team).*")] } == ["apps"])
        // The certificate or the App ID changed: nothing is sent.
        for renewed in [try changed { $0.certificateSerials = ["FF"] }, try changed { $0.applicationIdentifier = "X.other" },
                        try changed { $0.missingEntitlements = ["aps-environment"] },
                        .failure(BackendJSON.Failure(message: "gone", kind: "appIDMissing"))] {
            #expect(try await reinstalled { $0.renewed = renewed }.count == 2)
        }
        // Refused, not shown, or shown for another certificate or no later date.
        #expect(try await reinstalled { $0.installError = BackendJSON.Failure(message: "misagent operation failed") }.last == "apps")
        _ = try await reinstalled { $0.shown = [] }
        _ = try await reinstalled { $0.shown[0].certificateSerials = ["FF"] }
        let old = Fixtures.installRecord(Fixtures.libraryApp("TV", bundleID: "x"), udid: "TV").expiresAt
        _ = try await reinstalled {
            $0.renewed = try changed { $0.expiresAt = old }
            $0.shown[0].expiresAt = old
        }
    }

    @Test("An Apple TV that does not answer is not installed on")
    func unreachable() async throws {
        fake.sleepsAfter = 0
        let asleep = try await renew(makeModel())
        #expect(asleep.stage == .failed && asleep.message.contains("Salon") && asleep.message != reinstalls)
        #expect(fake.log == ["apps", "apps"])
    }

    @Test("One that forgot this Mac has to be paired again")
    func forgotten() async throws {
        fake.sleepsAfter = 0
        fake.refusal = "Pair verify failed"
        let job = try await renew(makeModel())
        #expect(job.stage == .failed && job.problem == .other)
        #expect(job.message == DeviceServiceError.backend("Pair verify failed").localizedDescription && job.message != fake.refusal)
    }

    @Test("Nor is one that falls asleep on the way")
    func fallsAsleep() async throws {
        fake.sleepsAfter = 1
        fake.installError = BackendJSON.Failure(message: "connection timed out")
        let job = try await renew(makeModel())
        #expect(job.stage == .failed && job.message.contains("Salon") && job.message != reinstalls)
    }

    @Test("A problem with signing in ends the renewal",
          arguments: ["sessionExpired", "sessionMissing", "locked", "anisette", "network", "wrongPassword", "signInRefused"])
    func signIn(kind: String) async throws {
        fake.renewed = .failure(BackendJSON.Failure(message: "x", kind: kind))
        let job = try await renew(makeModel())
        #expect(job.stage == .failed && job.message != reinstalls && !fake.log.contains("profiles"))
    }

    @Test("An app deleted on the Apple TV is not put back by itself")
    func missing() async throws {
        fake.apps = []
        #expect(try await renew(makeModel(), manual: false).message == String(localized: "Uygulama artık cihazda değil, bu yüzden yenilenmedi."))
        #expect(try await renew(makeModel()).message == reinstalls)
    }

    @Test("Only known Apple ID installs on an Apple TV are renewed with a profile")
    func whichWay() {
        func check(_ change: (inout InstallRecord) -> Void = { _ in }, library: String? = "1.0", kind: Device.Kind = .appletv) -> Bool {
            let model = makeModel(change, library: library, kind: kind)
            return model.renewsWithProfile(model.installRecords[0])
        }
        #expect(check() && check(library: nil))
        #expect(!check(kind: .iphone) && !check(kind: .ipad))
        #expect(!check { $0.mode = .certificate })
        #expect(!check { $0.applicationIdentifier = nil })
        #expect(!check { $0.certificateSerial = nil } && !check { $0.certificateSerial = "" })
        // A newer file in the Library is still installed; an older one is not in the way.
        #expect(!check(library: "2.0") && check(library: "0.9") && !check { $0.installedVersion = nil })
    }

    @Test("A disconnected Apple TV waits")
    func disconnected() {
        let model = makeModel()
        model.devices = []
        #expect(model.refresh(model.installRecords[0], manual: true) == String(localized: "\("Salon") bağlanınca yenilenecek."))
        #expect(model.jobs.isEmpty)
    }
}
