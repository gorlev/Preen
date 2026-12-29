// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Apps with a VPN: extensions with profiles of their own, and free accounts.
@MainActor
struct CapabilityTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private let link = URL(string: "https://example.com/vpn.ipa")!
    private static let network = AppCapabilities.networkExtension
    private static let needed = [BundleCapabilities(suffix: "", entitlements: [network]),
                                 BundleCapabilities(suffix: ".tunnel", entitlements: [network]),
                                 BundleCapabilities(suffix: ".widget", entitlements: [])]

    /// An app with a packet tunnel and a widget.
    nonisolated private static func ipa(binary: Data? = nil) throws -> URL {
        func plugIn(_ name: String, _ point: String) throws -> [SampleArchive.File] {
            let info: [String: Any] = ["CFBundleIdentifier": "com.example.vpn.\(name)", "CFBundleExecutable": name,
                                       "NSExtension": ["NSExtensionPointIdentifier": point]]
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            return [.init(name: "Payload/App.app/PlugIns/\(name).appex/Info.plist", data: plist, isDeflated: true),
                    .init(name: "Payload/App.app/PlugIns/\(name).appex/\(name)",
                          data: binary ?? SampleArchive.executable(isEncrypted: false), isDeflated: true)]
        }
        return try SampleArchive.ipa("com.example.vpn", binary: binary,
                                     extra: plugIn("tunnel", "com.apple.networkextension.packet-tunnel")
                                         + plugIn("widget", "com.apple.widgetkit-extension"))
    }

    private func makeModel(isFree: Bool, records: [InstallRecord] = [], knowsLinks: Bool = false) async throws -> PhoneModel {
        var account = Sample.account
        account.teams = [AppleTeam(id: "TEAM", name: "Ad", isFree: isFree)]
        let all = [Sample.record(Sample.ownID, days: 2)] + records
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: account, records: all))
        try Data().write(to: store.pairing)
        backend.installed = all.map { Sample.deviceApp($0.bundleIdentifier) }
        backend.now = Sample.now
        backend.session = AppleSession(email: account.email, teams: account.teams)
        var tools = InstallTools(download: { _, to, _ in try FileManager.default.copyItem(at: Self.ipa(), to: to) },
                                 sign: { _, output, _, _ in try Data("signed".utf8).write(to: output) },
                                 metadata: { _ in nil }, freeSpace: { nil })
        if knowsLinks { tools.hasNetworkExtension = { _ in true } }
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: { Sample.now }, tools: tools, systemVersion: "17.4")
        await model.activate()
        return model
    }

    // MARK: Installing

    @Test func readsWhatAnAppNeeds() throws {
        let ipa = try Self.ipa()
        #expect(AppCapabilities.needed(by: ipa) == Self.needed)
        var options = SigningOptions()
        options.removeExtensions = true
        #expect(AppCapabilities.needed(by: ipa, options: options).isEmpty)
        #expect(try IPAFile(reading: ipa).hasNetworkExtension)
        #expect(try !IPAFile(reading: SampleArchive.ipa()).hasNetworkExtension)
        #expect(AppCapabilities.needed(by: try SampleArchive.ipa()).isEmpty)
    }

    @Test func aPaidTeamAsksForItAndRemembersIt() async throws {
        let model = try await makeModel(isFree: false)
        await model.open(file: try Self.ipa())
        #expect(try !model.lacksVPN(#require(model.incoming)))
        await model.installIncoming()
        #expect(model.installProblem == nil)
        #expect(backend.provisionRequests.map(\.capabilities) == [Self.needed])
        #expect(store.load()?.records.first { $0.bundleIdentifier.hasPrefix("com.example.vpn") }?.capabilities == Self.needed)
    }

    @Test func otherAppsAskForNothing() async throws {
        let model = try await makeModel(isFree: false)
        await model.open(file: try SampleArchive.ipa())
        await model.installIncoming()
        #expect(backend.provisionRequests.map(\.capabilities) == [[]])
        #expect(store.load()?.records.allSatisfy { $0.capabilities == nil } == true)
    }

    @Test func aFreeAccountIsWarnedAndCanGoOn() async throws {
        let model = try await makeModel(isFree: true)
        await model.open(file: try Self.ipa())
        #expect(try model.lacksVPN(#require(model.incoming)))
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.provisionRequests.map(\.capabilities) == [[]])
    }

    @Test func aLinkIsLookedAtWhileTheSheetIsOpen() async throws {
        let model = try await makeModel(isFree: true, knowsLinks: true)
        await model.open(link: link)
        for _ in 0..<500 where model.incoming?.hasNetworkExtension != true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try model.lacksVPN(#require(model.incoming)))
        model.incoming?.options.removeExtensions = true
        #expect(try !model.lacksVPN(#require(model.incoming)))
    }

    /// When only the download shows the VPN, the user hears of it before the
    /// install and can still go on.
    @Test func aVPNFoundInTheDownloadStopsOnce() async throws {
        let model = try await makeModel(isFree: true)
        await model.open(link: link)
        await model.installIncoming()
        #expect(model.installProblem?.kind == .vpnNeedsPaidAccount && backend.installedIDs.isEmpty)
        await model.installIncoming()
        #expect(model.installProblem == nil && backend.installedIDs.count == 1)
    }

    @Test func nothingIsInstalledWhenTheAppIDLacksIt() async throws {
        let model = try await makeModel(isFree: false)
        backend.provisioned = AppProvision(
            p12URL: link, p12Password: "", profileURL: link, bundleIdentifier: "com.example.vpn.TEAM",
            applicationIdentifier: "TEAM.com.example.vpn.TEAM", certificateSerial: "AB12", certificateSerials: ["AB12"],
            expiresAt: Sample.days(300), missingEntitlements: [Self.network])
        await model.open(file: try Self.ipa())
        await model.installIncoming()
        #expect(model.installProblem?.kind == .networkExtensionsOff && backend.installedIDs.isEmpty)
    }

    // MARK: Notifications

    private func notified(missing: [String] = []) -> AppProvision {
        AppProvision(p12URL: link, p12Password: "", profileURL: link, bundleIdentifier: "com.example.vpn",
                     applicationIdentifier: "TEAM.com.example.vpn.TEAM", certificateSerial: "AB12", certificateSerials: ["AB12"],
                     expiresAt: Sample.days(300), missingEntitlements: missing)
    }

    @Test func signsForNotificationsUnderTheOwnBundleID() async throws {
        let model = try await makeModel(isFree: false)
        backend.provisioned = notified()
        await model.open(file: try Self.ipa())
        #expect(try model.offersNotifications(for: #require(model.incoming)))
        model.changeOptions { $0.signsForNotifications = true }
        #expect(try model.signsForNotifications(#require(model.incoming)))
        await model.installIncoming()
        let request = try #require(backend.provisionRequests.first)
        #expect(request.bundleIdentifier == "com.example.vpn" && request.existingAppID == nil)
        #expect(request.capabilities.first?.entitlements == [Self.network, AppCapabilities.push])
    }

    @Test func aFreeAccountCannotHaveNotifications() async throws {
        let model = try await makeModel(isFree: true)
        await model.open(file: try Self.ipa())
        model.changeOptions { $0.signsForNotifications = true }
        #expect(try !model.offersNotifications(for: #require(model.incoming)))
        await model.installIncoming()
        #expect(backend.provisionRequests.first?.bundleIdentifier == "com.example.vpn.TEAM")
        #expect(store.load()?.records.allSatisfy { !$0.options.signsForNotifications } == true)
    }

    @Test func nothingIsInstalledWithoutTheNotifications() async throws {
        let model = try await makeModel(isFree: false)
        backend.provisioned = notified(missing: [AppCapabilities.push])
        await model.open(file: try Self.ipa())
        model.changeOptions { $0.signsForNotifications = true }
        await model.installIncoming()
        #expect(model.installProblem?.kind == .notificationsOff && backend.installedIDs.isEmpty)
    }

    // MARK: Renewing

    private func renewed(tunnel: String = "TEAM.vpn.tunnel", serials: [String] = ["AB12"]) -> RenewedProfile {
        var profile = Sample.profile("vpn", days: 7)
        profile.extensions = [ExtensionProfile(bundleIdentifier: "vpn.tunnel", fileURL: URL(fileURLWithPath: "/profiles/tunnel"),
                                               applicationIdentifier: tunnel, certificateSerials: serials)]
        return profile
    }

    private func renew(_ profile: RenewedProfile) async throws -> PhoneModel {
        var record = Sample.record("vpn", days: 1)
        record.capabilities = Self.needed
        let model = try await makeModel(isFree: false, records: [record])
        backend.renewed["vpn"] = profile
        await model.renew(only: model.apps.first { !$0.isPreen }?.id)
        return model
    }

    @Test func renewsTheExtensionsToo() async throws {
        let model = try await renew(renewed())
        #expect(backend.requests.map(\.capabilities) == [Self.needed])
        #expect(backend.installedFiles.map(\.lastPathComponent) == ["tunnel", "vpn"])
        #expect(model.summary == .init(renewed: 1, failed: 0))
    }

    @Test(arguments: [("TEAM.other", "AB12"), ("TEAM.vpn.tunnel", "CD34")])
    func installsNoneOfTheProfilesIfOneDoesNotFit(tunnel: String, serial: String) async throws {
        let model = try await renew(renewed(tunnel: tunnel, serials: [serial]))
        #expect(backend.installedFiles.isEmpty && model.summary == .init(renewed: 0, failed: 1))
    }

    // MARK: Signing

    @Test func signsExtensionsWithTheirOwnProfile() throws {
        let ipa = try Self.ipa(binary: Data(contentsOf: #require(Bundle.main.executableURL)))
        let folder = ipa.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (p12, output) = (folder.appending(path: "a.p12"), folder.appending(path: "signed.ipa"))
        try CertificateSample.p12.write(to: p12)
        func write(_ id: String, _ more: [String: Any] = [:]) throws -> URL {
            let url = folder.appending(path: "\(id).mobileprovision")
            try CertificateSample.profile(id, entitlements: more).write(to: url)
            return url
        }
        let id = "org.example.signed"
        let tunnel = try write("\(id).tunnel", [Self.network: ["packet-tunnel-provider"]])
        let provision = AppProvision(
            p12URL: p12, p12Password: CertificateSample.password, profileURL: try write(id), bundleIdentifier: id,
            applicationIdentifier: "TEAM.\(id)", certificateSerial: "AB12", certificateSerials: ["AB12"],
            extensions: [ExtensionProfile(bundleIdentifier: "\(id).tunnel", fileURL: tunnel,
                                          applicationIdentifier: "TEAM.\(id).tunnel", certificateSerials: ["AB12"])])
        try PhoneSigner.sign(ipa, to: output, with: provision, options: .none)

        let zip = try ZipFile(url: output)
        func file(_ path: String) throws -> Data? {
            try zip.entries.first { $0.name == "Payload/App.app/\(path)" }.map { try zip.read($0, upTo: 1 << 30) }
        }
        func entitlements(_ path: String) throws -> [String: Any] {
            var reader = EntitlementReader()
            _ = reader.take(try #require(try file(path)))
            return reader.entitlements
        }
        #expect(try file("PlugIns/tunnel.appex/embedded.mobileprovision") == Data(contentsOf: tunnel))
        #expect(try entitlements("PlugIns/tunnel.appex/tunnel")[Self.network] as? [String] == ["packet-tunnel-provider"])
        #expect(try entitlements("PlugIns/tunnel.appex/tunnel")["application-identifier"] as? String == "TEAM.\(id).tunnel")
        let seal = try #require(try file("PlugIns/tunnel.appex/_CodeSignature/CodeResources"))
        #expect(String(decoding: seal, as: UTF8.self).contains("embedded.mobileprovision"))
        // The others are signed as before.
        #expect(try file("PlugIns/widget.appex/embedded.mobileprovision") == nil)
        #expect(try entitlements("App")["application-identifier"] as? String == "TEAM.\(id)")
        #expect(try entitlements("App")[Self.network] == nil)
        #expect(try entitlements("PlugIns/widget.appex/widget")["application-identifier"] as? String == "TEAM.\(id)")
        if let copy = ProcessInfo.processInfo.environment["PREEN_SIGNED_VPN_COPY"] {
            try? FileManager.default.removeItem(atPath: copy)
            try FileManager.default.copyItem(atPath: output.path, toPath: copy)
        }
    }
}
