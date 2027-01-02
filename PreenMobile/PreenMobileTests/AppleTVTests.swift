// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

struct AppleTVRulesTests {
    private let salon = AppleTV(id: "TV1", name: "Salon")
    private let bedroom = AppleTV(id: "TV2", name: "Yatak Odası")

    private func app(_ bundleID: String, on tv: AppleTV.ID = "TV1", days: Double = 7) -> AppleTVApp {
        AppleTVApp(bundleIdentifier: bundleID, originalIdentifier: bundleID, name: bundleID, version: "1", appleTV: tv,
                   installedAt: Sample.now, expiresAt: Sample.days(days))
    }

    @Test func onlyAppsForNothingElseGoToATV() {
        #expect(AppleTVRules.isForAppleTV([3]))
        for families in [[], [1], [2], [1, 2], [1, 3], [2, 3]] { #expect(!AppleTVRules.isForAppleTV(families)) }
        for families in [[], [1], [1, 2], [1, 3]] {
            #expect(AppleTVRules.refusal(families: families, minOSVersion: nil, systemVersion: "26")?.kind == .appleTV(.otherPlatform))
        }
        #expect(AppleTVRules.refusal(families: [3], minOSVersion: "26.0", systemVersion: "26.1") == nil)
        #expect(AppleTVRules.refusal(families: [3], minOSVersion: "27.0", systemVersion: "26.1")?.kind == .appleTV(.systemTooOld("27.0")))
        // The Apple TV has the last word when its version is not known.
        #expect(AppleTVRules.refusal(families: [3], minOSVersion: "27.0", systemVersion: "") == nil)
        #expect(AppleTVRules.refusal(families: [3], isEncrypted: true, minOSVersion: nil, systemVersion: "26")?.kind == .encryptedApp)
    }

    @Test func asksOnlyWhenThereAreSeveral() {
        var list = AppleTVList()
        #expect(AppleTVRules.target(in: list, chosen: nil) == nil)
        list.add(salon)
        #expect(AppleTVRules.target(in: list, chosen: nil) == "TV1" && AppleTVRules.target(in: list, chosen: "GONE") == "TV1")
        list.add(bedroom)
        #expect(AppleTVRules.target(in: list, chosen: nil) == nil && AppleTVRules.target(in: list, chosen: "TV2") == "TV2")
        list.add(app("com.a", on: "TV2"))
        #expect(AppleTVRules.target(in: list, chosen: nil) == "TV2")
    }

    @Test func theListFollowsTheAppleTV() {
        var list = AppleTVList(tvs: [salon, bedroom])
        for item in [app("com.a", days: 7), app("com.b", days: 2), app("com.a", on: "TV2")] { list.add(item) }
        #expect(list.apps(on: "TV1").map(\.bundleIdentifier) == ["com.b", "com.a"])
        list.add(app("com.b", days: 9))
        #expect(list.apps(on: "TV1").map(\.bundleIdentifier) == ["com.a", "com.b"])
        list.take([Sample.deviceApp("com.b")], on: "TV1")
        #expect(list.apps.map(\.id).sorted() == ["TV1 com.b", "TV2 com.a"])
        // Pairing again keeps what is there.
        list.add(salon)
        #expect(list.tvs.count == 2 && list.apps.count == 2)
        list.forget("TV1")
        #expect(list.tvs == [bedroom] && list.apps.map(\.appleTV) == ["TV2"] && list.lastUsed == nil)
    }

    @Test func readsListsFromBeforeRenewing() throws {
        let old = Data("""
        {"tvs": [{"id": "TV1", "name": "Salon", "systemVersion": "26.1"}], "lastUsed": "TV1", "apps": [{
          "bundleIdentifier": "com.a.TEAM", "originalIdentifier": "com.a", "name": "A", "version": "1", "appleTV": "TV1",
          "installedAt": 0, "expiresAt": 1}]}
        """.utf8)
        let list = try JSONDecoder().decode(AppleTVList.self, from: old)
        #expect(list.apps.count == 1 && list.apps[0].options == nil && list.apps[0].renewal(for: Sample.account) == .needsInstall)
    }

    @Test func saysWhatWentWrong() {
        func kind(_ text: String) -> PhoneProblem.Kind { AppleTVRules.problem(PhoneProblem(.device, details: text)).kind }
        #expect(kind("the paired device was not found on the local network") == .appleTV(.notFound))
        #expect(kind("connection to the paired device timed out") == .appleTV(.unreachable))
        #expect(kind("error returned from device: This device has reached the maximum number of installed apps") == .appleTV(.noPlace))
        #expect(kind("error returned from device: ApplicationVerificationFailed") == .appleTV(.refused))
        #expect(kind("misagent operation failed") == .appleTV(.profileRefused))
        #expect(kind("misagent: service not found") == .appleTV(.profileRefused))
        #expect(kind("misagent: timeout") == .appleTV(.unreachable))
        #expect(kind("MismatchedApplicationIdentifierEntitlement") == .appleTV(.signedDifferently))
        #expect(kind("the device has no wireless pairing") == .appleTV(.recordMissing))
        #expect(kind("Pair verify failed") == .appleTV(.pairingRejected))
        #expect(AppleTVRules.problem(PhoneProblem(.noSpace)).kind == .noSpace)
        #expect(AppleTVRules.pairingProblem("SRP auth failed", sentCode: true).kind == .appleTV(.wrongCode))
        #expect(AppleTVRules.pairingProblem("Pairing rejected: busy", sentCode: false).kind == .appleTV(.notPaired))
        #expect(AppleTVRules.pairingProblem("Apple TV pairing timed out", sentCode: true).kind == .appleTV(.notPaired))
    }

    @Test func profilesForATVAndForThePhoneStayApart() throws {
        let identity = try SigningMaterial.checkedIdentity(in: CertificateSample.p12, password: CertificateSample.password)
        func kind(_ profile: Data, tvs: [String] = ["TV1"]) throws -> PhoneProblem.Kind? {
            let profile = try SigningMaterial.profile(profile)
            do { _ = try CertificateRules.certificate(identity, with: profile, appleTVs: tvs, now: Sample.now) } catch {
                return PhoneProblem.from(error).kind
            }
            return nil
        }
        #expect(try kind(CertificateSample.profile(devices: ["TV1"], platforms: ["tvOS"])) == nil)
        #expect(try kind(CertificateSample.profile(devices: ["TV1"])) == .appleTV(.profilePlatform))
        #expect(try kind(CertificateSample.profile(devices: ["TV1"], platforms: [])) == .appleTV(.profilePlatform))
        #expect(try kind(CertificateSample.profile(devices: ["TV2"], platforms: ["tvOS"])) == .appleTV(.notInProfile))
        #expect(try kind(CertificateSample.profile(devices: nil, platforms: ["tvOS"])) == .certificate(.noDevices))
        let certificate = try CertificateRules.certificate(
            identity, with: SigningMaterial.profile(CertificateSample.profile(devices: ["TV1"], platforms: ["tvOS"])), appleTVs: ["TV1", "TV2"], now: Sample.now)
        #expect(certificate.allows(appleTV: "TV1") && !certificate.allows(appleTV: "TV2") && !certificate.allows(appleTV: nil))
    }

    // MARK: Bonjour

    @Test func readsAddresses() {
        var four = sockaddr_in()
        (four.sin_family, four.sin_port) = (sa_family_t(AF_INET), UInt16(49152).bigEndian)
        inet_pton(AF_INET, "192.168.1.7", &four.sin_addr)
        #expect(NearbyServices.address(Data(bytes: &four, count: MemoryLayout.size(ofValue: four))) == .init(ip: "192.168.1.7", scope: 0))
        var six = sockaddr_in6()
        (six.sin6_family, six.sin6_scope_id) = (sa_family_t(AF_INET6), 4)
        inet_pton(AF_INET6, "fe80::1", &six.sin6_addr)
        #expect(NearbyServices.address(Data(bytes: &six, count: MemoryLayout.size(ofValue: six))) == .init(ip: "fe80::1", scope: 4))
        #expect(NearbyServices.address(Data([1, 2])) == nil)
        #expect(NearbyServices.text(NetService.data(fromTXTRecord: ["authTag": Data("kXjlTr2l".utf8)])) == ["authTag": "kXjlTr2l"])
        #expect(NearbyServices.text(Data()).isEmpty)
    }

    /// The backend reads the list this phone hands over.
    @Test func theBackendTakesTheList() throws {
        let service = NearbyServices.Service(type: NearbyServices.types[0], name: "Salon", port: 49152,
                                             addresses: [.init(ip: "192.168.1.7", scope: 0)], txt: [:])
        NearbyServices.passToBackend([service])
        let raw = try #require(preen_idevice_discover_apple_tvs_json())
        defer { preen_string_free(raw) }
        let found = try JSONDecoder().decode([AppleTVCandidate].self, from: Data(String(cString: raw).utf8))
        #expect(found.map(\.name) == ["Salon"])
        NearbyServices.passToBackend([])
    }

    @Test func theAppMayLookForThem() throws {
        let allowed = try #require(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String])
        for type in NearbyServices.types { #expect(allowed.contains(String(type.dropLast()))) }
    }
}

@MainActor
struct AppleTVTests {
    private let backend = FakePhoneBackend()
    private let tvBackend = FakeAppleTVBackend()
    private let store = Sample.store()
    private let salon = AppleTV(id: "TV1", name: "Salon", systemVersion: "26.1")
    private let bedroom = AppleTV(id: "TV2", name: "Yatak Odası", systemVersion: "26.1")
    private let link = URL(string: "https://example.com/app.ipa")!
    private let signings = Signings()

    /// The options of every app that was signed.
    private final class Signings: @unchecked Sendable { var options: [SigningOptions] = [] }
    private var signed: [SigningOptions] { signings.options }

    private func makeTVs() -> AppleTVModel {
        AppleTVModel(store: store, backend: tvBackend, interval: .milliseconds(5),
                     passwords: PasswordStore(service: "com.preen.tests.\(UUID().uuidString)"))
    }

    private func makeModel(tvs: [AppleTV] = [], account: PhoneTransfer.Account? = Sample.account, families: [Int] = [3],
                           metadata: IPAMetadata? = nil) async throws -> PhoneModel {
        let records = [Sample.record(Sample.ownID, days: 2)]
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: account, records: records))
        try Data().write(to: store.pairing)
        try store.save(AppleTVList(tvs: tvs))
        tvBackend.records = tvs
        tvBackend.nextApp = Sample.deviceApp("com.example.app.TEAM")
        backend.installed = [Sample.deviceApp(Sample.ownID)]
        backend.now = Sample.now
        let tools = InstallTools(download: { _, to, _ in
            try FileManager.default.copyItem(at: SampleArchive.ipa(families: families), to: to)
        }, sign: { [signings] _, output, _, options in
            signings.options.append(options)
            try Data("signed".utf8).write(to: output)
        }, metadata: { _ in metadata }, freeSpace: { nil })
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: { Sample.now }, tools: tools, systemVersion: "17.4", appleTVs: makeTVs())
        await model.activate()
        return model
    }

    private func wait(for condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: Pairing

    private func startPairing(_ tvs: AppleTVModel) async -> Task<AppleTV?, Never> {
        tvBackend.nearby = [AppleTVCandidate(id: "1", name: "Salon")]
        let task = Task { await tvs.pair { false } }
        await wait { !tvs.candidates.isEmpty }
        await tvs.choose(tvs.candidates[0])
        await wait { tvs.pairing == .awaitingCode("Salon") }
        return task
    }

    @Test func pairsWithTheCodeAndRemembersTheTV() async throws {
        let tvs = makeTVs()
        tvBackend.pairs = salon
        let task = await startPairing(tvs)
        await tvs.submit(code: "123456")
        #expect(await task.value == salon)
        #expect(tvs.list.tvs == [salon] && store.loadAppleTVs().tvs == [salon] && tvBackend.searches == 0)
        // The folder with the private key is for Preen alone.
        let mode = try FileManager.default.attributesOfItem(atPath: store.appleTVs.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test func aWrongCodeCanBeTriedAgain() async throws {
        let tvs = makeTVs()
        tvBackend.pairs = salon
        let task = await startPairing(tvs)
        await tvs.submit(code: "000000")
        await wait { if case .failed = tvs.pairing { true } else { false } }
        guard case .failed(let problem) = tvs.pairing else { Issue.record("\(tvs.pairing)"); return }
        #expect(problem.kind == .appleTV(.wrongCode))
        await tvs.tryAgain()
        await wait { !tvs.candidates.isEmpty }
        await tvs.choose(tvs.candidates[0])
        await wait { tvs.pairing == .awaitingCode("Salon") }
        await tvs.submit(code: "123456")
        #expect(await task.value == salon)
    }

    @Test func otherDevicesAreNotKept() async throws {
        let tvs = makeTVs()
        let task = await startPairing(tvs)
        await tvs.submit(code: "123456")
        await wait { tvs.pairing == .failed(PhoneProblem(.appleTV(.otherDevice))) }
        #expect(tvs.pairing == .failed(PhoneProblem(.appleTV(.otherDevice))))
        #expect(tvBackend.forgotten == ["OTHER"] && tvs.list.tvs.isEmpty)
        task.cancel()
        #expect(await task.value == nil && tvBackend.state == .idle && tvBackend.searches == 0)
    }

    @Test func saysThatTheLocalNetworkIsOff() async throws {
        let tvs = makeTVs()
        let task = Task { await tvs.pair { true } }
        await wait { tvs.pairing == .failed(PhoneProblem(.localNetworkDenied)) }
        #expect(tvs.pairing == .failed(PhoneProblem(.localNetworkDenied)))
        task.cancel()
        _ = await task.value
    }

    // MARK: Installing

    @Test func installsOnTheOnlyTVAndKeepsItOutOfThePhonesList() async throws {
        let model = try await makeModel(tvs: [salon])
        let (phoneState, places) = (try? Data(contentsOf: store.phoneState), model.places)
        await model.open(file: try SampleArchive.ipa(families: [3]))
        let app = try #require(model.incoming)
        #expect(app.isForAppleTV && app.blocker == nil && app.appleTV == "TV1" && app.signer == .appleID)
        await model.installIncoming()

        #expect(model.installProblem == nil && tvBackend.installs == ["TV1"] && backend.installedIDs.isEmpty)
        let request = try #require(backend.provisionRequests.first)
        #expect(request.deviceKind == .appletv && request.deviceUDID == "TV1" && request.deviceName == "Salon")
        #expect(request.bundleIdentifier == "com.example.app.TEAM")
        let installed = try #require(model.incoming?.installedOnAppleTV)
        #expect(installed.expiresAt == Sample.days(7) && installed.originalIdentifier == "com.example.app")
        #expect(store.loadAppleTVs().apps == [installed])

        #expect(model.apps.map(\.isPreen) == [true] && model.places == places)
        #expect(store.load()?.records.count == 1 && store.load()?.origins == nil && (try? Data(contentsOf: store.phoneState)) == phoneState)
    }

    /// As the Mac signs an app again that had been signed so before.
    @Test func replacesACopyUnderAWildcardOfThePaidTeam() async throws {
        var paid = Sample.account
        paid.teams[0].isFree = false
        backend.session = AppleSession(email: "ad@ornek.com", teams: paid.teams)
        let model = try await makeModel(tvs: [salon], account: paid)
        var copy = Sample.deviceApp("com.example.app")
        copy.applicationIdentifier = "TEAM.*"
        tvBackend.installed["TV1"] = [copy]
        tvBackend.nextApp = copy
        backend.provisioned = AppProvision(
            p12URL: store.root, p12Password: "", profileURL: store.root, bundleIdentifier: "com.example.app",
            applicationIdentifier: "TEAM.*", certificateSerial: "AB12", certificateSerials: ["AB12"], expiresAt: Sample.days(300))
        await model.open(file: try SampleArchive.ipa(families: [3]))
        await model.installIncoming()
        #expect(model.installProblem == nil)
        #expect(tvBackend.installs == ["TV1"])
        let request = try #require(backend.provisionRequests.first)
        #expect(request.bundleIdentifier == "com.example.app" && request.existingAppID == "*")
    }

    @Test func asksWhichOfSeveral() async throws {
        let model = try await makeModel(tvs: [salon, bedroom])
        await model.open(file: try SampleArchive.ipa(families: [3]))
        #expect(model.incoming?.appleTV == nil)
        await model.installIncoming()
        #expect(tvBackend.installs.isEmpty && model.installProblem != nil)
        model.choose(appleTV: "TV2")
        await model.installIncoming()
        #expect(tvBackend.installs == ["TV2"])
    }

    @Test func withoutATVItOffersPairing() async throws {
        let model = try await makeModel()
        await model.open(file: try SampleArchive.ipa(families: [3]))
        #expect(model.incoming?.appleTV == nil && model.incoming?.blocker == nil)
        let pairing = Task { await model.pairAppleTV() }
        await wait { model.sheet == .appleTV }
        try model.appleTVs.change { $0.add(salon) }
        model.closeSheet(true)
        await pairing.value
        #expect(model.incoming?.appleTV == "TV1")
    }

    /// iOS would put it on this phone.
    @Test func withoutWiFiNothingGoesThroughTheWebInstall() async throws {
        var paid = Sample.account
        paid.teams[0].isFree = false
        let model = try await makeModel(tvs: [salon], account: paid)
        await model.open(file: try SampleArchive.ipa(families: [3]))
        backend.interfaceList = []
        await model.updateWiFi()
        let app = try #require(model.incoming)
        #expect(model.isOnWiFi == false && !model.installsFromWeb(app))
        let installing = Task { await model.installIncoming() }
        await wait { model.sheet == .wifi }
        #expect(model.sheet == .wifi)
        model.closeSheet(false)
        await installing.value
        #expect(tvBackend.installs.isEmpty && model.appleTVs.list.apps.isEmpty && store.load()?.webInstalls == nil)
    }

    @Test func appsForThePhoneNeverGoToATV() async throws {
        let model = try await makeModel(tvs: [salon], families: [1])
        await model.open(file: try SampleArchive.ipa(families: [1, 3]))
        #expect(model.incoming?.isForAppleTV == false && model.incoming?.appleTV == nil)
        // What a link leads to is not what it said before.
        var app = IncomingApp(origin: .download(link, source: nil), name: "A", bundleIdentifier: "com.example.app", version: "2")
        app.families = [3]
        model.incoming = model.completed(app)
        await model.installIncoming()
        #expect(model.installProblem?.kind == .appleTV(.otherPlatform) && tvBackend.installs.isEmpty && backend.installedIDs.isEmpty)
    }

    @Test func aDownloadThatIsForATVIsOfferedAgain() async throws {
        let model = try await makeModel(tvs: [salon])
        await model.open(link: link)
        #expect(model.incoming?.isForAppleTV == false)
        await model.installIncoming()
        #expect(model.installProblem?.kind == .appleTV(.appIsForAppleTV) && backend.installedIDs.isEmpty)
        #expect(model.incoming?.isForAppleTV == true && model.incoming?.appleTV == "TV1")
        await model.installIncoming()
        #expect(model.installProblem == nil && tvBackend.installs == ["TV1"])
    }

    @Test func looksBehindALinkFromASource() async throws {
        let metadata = IPAMetadata(name: "A", bundleIdentifier: "com.example.app", version: "2", buildVersion: nil,
                                   minOSVersion: "27.0", deviceFamilies: [3])
        let model = try await makeModel(tvs: [salon], metadata: metadata)
        let source = try SourceLoader.parse(Data("""
        {"name": "S", "apps": [{"name": "A", "bundleIdentifier": "com.example.app", "versions": [{"version": "2", "downloadURL": "\(link)"}]}]}
        """.utf8), sourceURL: link)
        model.offer(source.apps[0], version: try #require(source.apps[0].latest), from: source)
        await wait { model.incoming?.isForAppleTV == true }
        #expect(model.incoming?.limit?.kind == .appleTV(.systemTooOld("27.0")))
    }

    @Test func asleepMeansNothingIsDownloadedOrSigned() async throws {
        let model = try await makeModel(tvs: [salon])
        tvBackend.listError = PhoneProblem(.appleTV(.notFound))
        await model.open(file: try SampleArchive.ipa(families: [3]))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .appleTV(.notFound) && backend.provisionRequests.isEmpty)
        #expect(model.incoming != nil && model.installation == nil)
    }

    @Test func aFreeAccountHasThreePlacesOnEachTV() async throws {
        let model = try await makeModel(tvs: [salon])
        tvBackend.installed["TV1"] = ["a.TEAM", "b.TEAM", "c.TEAM"].map(Sample.deviceApp)
        await model.open(file: try SampleArchive.ipa(families: [3]))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .appleTV(.noPlace) && tvBackend.installs.isEmpty)
        // The same app again needs no other place.
        tvBackend.installed["TV1"] = ["a.TEAM", "b.TEAM", "com.example.app.TEAM"].map(Sample.deviceApp)
        await model.installIncoming()
        #expect(model.installProblem == nil && tvBackend.installs == ["TV1"])
    }

    @Test func aLostConnectionIsCheckedAfterwards() async throws {
        let model = try await makeModel(tvs: [salon])
        tvBackend.nextApp = DeviceApp(bundleIdentifier: "com.example.app.TEAM", name: "A", version: "2", build: "1",
                                      isSideloaded: true, applicationIdentifier: "TEAM.com.example.app.TEAM")
        tvBackend.installError = PhoneProblem(.appleTV(.unreachable))
        await model.open(file: try SampleArchive.ipa(families: [3]))
        await model.installIncoming()
        #expect(model.installProblem == nil && model.incoming?.installedOnAppleTV != nil)

        (tvBackend.nextApp, tvBackend.installError) = (nil, nil)
        tvBackend.installed = [:]
        await model.open(file: try SampleArchive.ipa(families: [3]))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .appleTV(.notInstalled) && model.appleTVs.list.apps.isEmpty)
    }

    @Test func signsWithACertificateForTVAlone() async throws {
        let model = try await makeModel(tvs: [salon, bedroom], account: nil)
        let tvs = model.appleTVs
        defer { tvs.certificateStore.passwords.removeAll() }
        try await tvs.addCertificate(p12: CertificateSample.p12, password: CertificateSample.password,
                                     profile: CertificateSample.profile(devices: ["TV1"], platforms: ["tvOS"]), now: Sample.now)
        let choice = SigningChoice.certificate(try #require(tvs.certificates.first).id)
        #expect(model.certificates.isEmpty && store.load()?.lastSigner == nil)
        // Not for this phone.
        await model.open(file: try SampleArchive.ipa())
        #expect(model.signingChoices(for: try #require(model.incoming)) == [.appleID])

        await model.open(file: try SampleArchive.ipa(families: [3]))
        model.choose(appleTV: "TV2")
        #expect(model.incoming?.signer == .appleID)
        model.choose(appleTV: "TV1")
        #expect(model.incoming?.signer == choice)
        tvBackend.nextApp = Sample.deviceApp("com.example.app")
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.provisionRequests.isEmpty)
        #expect(tvs.list.apps.first?.bundleIdentifier == "com.example.app" && tvs.list.apps.first?.expiresAt == Sample.days(200))
        #expect(store.load()?.lastSigner == nil)
    }

    // MARK: Options

    @Test func signsWithTheOptionsAndKeepsThem() async throws {
        let model = try await makeModel(tvs: [salon, bedroom])
        await model.open(file: try SampleArchive.ipa(minimum: "27.0", families: [3]))
        // What was set before it was known that the app is for Apple TV.
        model.changeOptions {
            ($0.displayName, $0.removeExtensions, $0.supportOlderOS) = (" Yeni Ad ", true, true)
            ($0.enableFileSharing, $0.iconID) = (true, "icon")
        }
        model.choose(appleTV: "TV1")
        #expect(model.incoming?.limit == nil && model.incoming?.options.phoneChangeCount == 3)
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.provisionRequests.first?.appName == "Yeni Ad")
        let options = try #require(signed.last)
        #expect(options.displayName == "Yeni Ad" && options.removeExtensions && options.supportOlderOS)
        #expect(!options.enableFileSharing && options.iconID == nil)
        let app = try #require(store.loadAppleTVs().apps.first)
        #expect(app.options == options && app.name == "Yeni Ad" && app.mode == .appleID && app.certificateSerial == "AB12")

        // The next version starts with them, on that Apple TV alone.
        await model.open(file: try SampleArchive.ipa(version: "3", families: [3]))
        model.choose(appleTV: "TV1")
        #expect(model.incoming?.options == options)
        model.choose(appleTV: "TV2")
        #expect(model.incoming?.options.phoneChangeCount == 0)
    }

    @Test func aVersionNumberStaysWithItsVersion() async throws {
        let model = try await makeModel(tvs: [salon])
        await model.open(file: try SampleArchive.ipa(families: [3]))
        model.changeOptions { $0.bundleVersion = "9" }
        // Lists the new version although the connection was lost.
        tvBackend.nextApp = DeviceApp(bundleIdentifier: "com.example.app.TEAM", name: "A", version: "9", build: "1",
                                      isSideloaded: true, applicationIdentifier: "TEAM.com.example.app.TEAM")
        tvBackend.installError = PhoneProblem(.appleTV(.unreachable))
        await model.installIncoming()
        #expect(model.installProblem == nil && model.appleTVs.list.apps.first?.version == "2")
        await model.open(file: try SampleArchive.ipa(families: [3]))
        #expect(model.incoming?.options.bundleVersion == "9")
        await model.open(file: try SampleArchive.ipa(version: "3", families: [3]))
        #expect(model.incoming?.options.bundleVersion == "")
    }

    // MARK: Renewing

    private let appID = "TEAM.com.example.app.TEAM"

    private func record(_ name: String = "app", options: SigningOptions? = nil) -> AppleTVApp {
        AppleTVApp(bundleIdentifier: "com.example.\(name).TEAM", originalIdentifier: "com.example.\(name)", name: name, version: "2",
                   appleTV: "TV1", installedAt: Sample.now, expiresAt: Sample.days(2), options: options, mode: .appleID,
                   applicationIdentifier: "TEAM.com.example.\(name).TEAM", certificateSerial: "00ab12")
    }

    /// A model with the apps on the Apple TV, and what Apple answers for them.
    private func makeRenewal(_ apps: [AppleTVApp], serials: [String] = ["AB12"]) async throws -> PhoneModel {
        let model = try await makeModel(tvs: [salon])
        try model.appleTVs.change { list in apps.forEach { list.add($0) } }
        tvBackend.installed["TV1"] = apps.map { app in
            var installed = Sample.deviceApp(app.bundleIdentifier)
            installed.applicationIdentifier = app.applicationIdentifier
            return installed
        }
        for app in apps {
            let file = store.root.appending(path: app.name)
            let identifier = app.applicationIdentifier ?? ""
            backend.renewed[app.bundleIdentifier] = RenewedProfile(fileURL: file, applicationIdentifier: identifier,
                                                                   certificateSerials: serials, expiresAt: Sample.days(7))
            tvBackend.profileFiles[file.path] = InstalledProfile(applicationIdentifier: identifier, expiresAt: Sample.days(7),
                                                                 certificateSerials: serials)
        }
        return model
    }

    private func failure(_ app: AppleTVApp, in model: PhoneModel) -> PhoneProblem.Kind? {
        if case .failed(let problem) = model.appleTVs.statuses[app.id] { problem.kind } else { nil }
    }

    @Test func renewsWithANewProfileAlone() async throws {
        let apps = [record(), record("other")]
        let model = try await makeRenewal(apps)
        let phone = try? Data(contentsOf: store.phoneState)
        #expect(await model.renewOnAppleTV("TV1", only: apps[0].id) == nil)
        #expect(model.appleTVs.statuses == [apps[0].id: .renewed] && tvBackend.installs.isEmpty)
        #expect(Set(store.loadAppleTVs().apps.map(\.expiresAt)) == [Sample.days(7), Sample.days(2)])
        let request = try #require(backend.requests.first)
        #expect(request.deviceKind == .appletv && request.deviceUDID == "TV1" && request.bundleIdentifier == apps[0].bundleIdentifier)
        // Nothing of it is about this phone.
        #expect(model.activity == .idle && model.statuses.isEmpty && model.summary == nil && backend.installedFiles.isEmpty)
        #expect((try? Data(contentsOf: store.phoneState)) == phone)

        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(store.loadAppleTVs().apps.allSatisfy { $0.expiresAt == Sample.days(7) })
    }

    @Test func remindsOfTheNextToRunOut() async throws {
        var old = record("old")
        old.expiresAt = Sample.days(-1)
        let plan = ExpiryReminders.plan(for: [record(), old], account: Sample.account, now: Sample.now)
        #expect(plan.map(\.id) == ["expiry.tv.1"] && plan.first?.date == Sample.days(1))
        #expect(plan.first?.subject == .appleTV(name: "app", renewal: .here) && plan.first?.isRenewable == false)
        #expect(plan.allSatisfy { ExpiryReminders.allIDs.contains($0.id) && $0.id.hasPrefix(ExpiryReminders.appleTVPrefix) })

        // Renewing moves them.
        let model = try await makeRenewal([record()])
        model.state?.remindersEnabled = true
        #expect(await model.renewOnAppleTV("TV1") == nil)
        let scheduled = try #require(model.reminders as? RecordingReminders).scheduled
        #expect(scheduled.filter { $0.id.hasPrefix(ExpiryReminders.appleTVPrefix) }.map(\.date) == [Sample.days(4), Sample.days(6)])
    }

    @Test func renewsExtensionsFirst() async throws {
        let app = record()
        let model = try await makeRenewal([app])
        let (own, file) = (store.root.appending(path: "app"), store.root.appending(path: "shelf"))
        backend.renewed[app.bundleIdentifier]?.extensions = [
            .init(bundleIdentifier: "com.example.app.TEAM.shelf", fileURL: file, applicationIdentifier: appID + ".shelf", certificateSerials: ["AB12"]),
        ]
        // Without the extension's the app would not open with all it has.
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(failure(app, in: model) == .appleTV(.unconfirmed) && tvBackend.installedFiles == [file.path, own.path])
        #expect(model.appleTVs.list.apps.first?.expiresAt == Sample.days(2))
        tvBackend.profileFiles[file.path] = InstalledProfile(applicationIdentifier: appID + ".shelf", expiresAt: Sample.days(7),
                                                             certificateSerials: ["AB12"])
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(model.appleTVs.statuses[app.id] == .renewed)
    }

    @Test func aProfileThatDoesNotFitIsNotInstalled() async throws {
        let app = record()
        let model = try await makeRenewal([app], serials: ["FF"])
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(failure(app, in: model) == .appleTV(.needsInstall))
        backend.renewed[app.bundleIdentifier]?.certificateSerials = ["AB12"]
        backend.renewed[app.bundleIdentifier]?.applicationIdentifier = "TEAM.com.example.another"
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(failure(app, in: model) == .appleTV(.needsInstall))
        // Signed again elsewhere: Apple is not asked.
        let asked = backend.requests.count
        tvBackend.installed["TV1"]?[0].applicationIdentifier = "TEAM.*"
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(failure(app, in: model) == .appleTV(.needsInstall) && backend.requests.count == asked)
        #expect(tvBackend.installedFiles.isEmpty && model.appleTVs.list.apps.first?.expiresAt == Sample.days(2))
    }

    @Test func aWildcardOfThePaidTeamIsRenewed() async throws {
        var app = record()
        (app.applicationIdentifier, app.inPlaceAppID) = ("TEAM.*", "*")
        let model = try await makeRenewal([app])
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(model.appleTVs.statuses[app.id] == .renewed && backend.requests.first?.existingAppID == "*")
    }

    /// Another certificate's profile for the App ID says nothing about the app.
    @Test func onlyWhatTheTVShowsCounts() async throws {
        let app = record()
        let model = try await makeRenewal([app])
        tvBackend.profileFiles = [:]
        tvBackend.profileList["TV1"] = [InstalledProfile(applicationIdentifier: appID, expiresAt: Sample.days(300), certificateSerials: ["FF"])]
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(failure(app, in: model) == .appleTV(.unconfirmed))
        tvBackend.profileError = AppleTVRules.problem(PhoneProblem(.device, details: "misagent operation failed"))
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(failure(app, in: model) == .appleTV(.profileRefused))
        #expect(store.loadAppleTVs().apps.first?.expiresAt == Sample.days(2))
    }

    @Test func aSleepingTVEndsTheRunBeforeAppleIsAsked() async throws {
        let model = try await makeRenewal([record(), record("other")])
        tvBackend.listError = PhoneProblem(.appleTV(.notFound))
        #expect(await model.renewOnAppleTV("TV1")?.kind == .appleTV(.notFound))
        #expect(backend.requests.isEmpty && model.appleTVs.statuses.isEmpty && model.activity == .idle)
        // Falling asleep on the way leaves the others for later.
        tvBackend.listError = nil
        tvBackend.profileError = PhoneProblem(.appleTV(.unreachable))
        #expect(await model.renewOnAppleTV("TV1")?.kind == .appleTV(.unreachable))
        #expect(backend.requests.count == 1 && model.appleTVs.statuses.isEmpty)
    }

    @Test func othersAreNotRenewed() async throws {
        var (own, foreign, old) = (record("own"), record("foreign"), record("old"))
        own.mode = .certificate
        foreign.applicationIdentifier = "OTHER.com.example.foreign"
        (old.mode, old.applicationIdentifier, old.certificateSerial) = (nil, nil, nil)
        #expect(own.renewal(for: Sample.account) == .ownCertificate)
        #expect(foreign.renewal(for: Sample.account) == .otherAccount)
        #expect(old.renewal(for: Sample.account) == .needsInstall)
        let model = try await makeRenewal([own, foreign, old])
        #expect(await model.renewOnAppleTV("TV1") == nil)
        #expect(backend.requests.isEmpty && model.appleTVs.statuses.isEmpty)
    }

    // MARK: Forgetting

    @Test func forgetsATVAndEverything() async throws {
        let model = try await makeModel(tvs: [salon, bedroom])
        #expect(await model.forgetAppleTV("TV1") == nil)
        #expect(tvBackend.records == [bedroom] && store.loadAppleTVs().tvs == [bedroom])
        await model.removeData()
        #expect(tvBackend.records.isEmpty && model.appleTVs.list == AppleTVList() && !store.exists(store.appleTVs))
    }
}
