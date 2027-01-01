// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import UIKit
@testable import Preen

struct CertificateRulesTests {
    private func problem(p12: Data = CertificateSample.p12, password: String = CertificateSample.password,
                         profile: Data = CertificateSample.profile(), now: Date = Sample.now) -> CertificateProblem? {
        do {
            let identity = try SigningMaterial.checkedIdentity(in: p12, password: password)
            _ = try CertificateRules.certificate(identity, with: SigningMaterial.profile(profile), udid: "PHONE", now: now)
            return nil
        } catch let problem as PhoneProblem {
            if case .certificate(let kind) = problem.kind { return kind }
            Issue.record("\(problem)")
        } catch { Issue.record("\(error)") }
        return nil
    }

    @Test func readsACertificateWithItsProfile() throws {
        let identity = try SigningMaterial.checkedIdentity(in: CertificateSample.p12, password: CertificateSample.password)
        #expect(identity.commonName == "Test Certificate" && identity.serial == "AB12")
        #expect(identity.expiresAt == Sample.days(300) && identity.certificate == CertificateSample.identity.certificate)
        let certificate = try CertificateRules.certificate(
            identity, with: SigningMaterial.profile(CertificateSample.profile("com.example.*")), udid: "phone", now: Sample.now)
        #expect(certificate.appID == "com.example.*" && certificate.teamID == "TEAM" && certificate.expiresAt == Sample.days(200))
    }

    @Test func saysWhatIsWrong() {
        typealias S = CertificateSample
        #expect(problem() == nil)
        #expect(problem(p12: Data("no".utf8)) == .unreadable)
        #expect(problem(password: "wrong") == .wrongPassword)
        #expect(problem(p12: S.identity.p12(withPassword: S.password, hasKey: false)) == .noPrivateKey)
        #expect(problem(now: Sample.days(301)) == .expired)
        #expect(problem(profile: Data("no".utf8)) == .profileUnreadable)
        #expect(problem(profile: S.profile(days: -1)) == .profileExpired)
        #expect(problem(profile: S.profile(for: S.other)) == .otherCertificate)
        #expect(problem(profile: S.profile(devices: ["OTHER"])) == .otherPhone)
        #expect(problem(profile: S.profile(devices: nil)) == .noDevices)
        #expect(problem(profile: S.profile(devices: nil, isForAll: true)) == nil)
        #expect(problem(profile: S.profile(devices: ["ph-one"])) == nil)
        #expect(problem(profile: S.profile(platforms: ["tvOS"])) == .otherPlatform)
    }

    // MARK: Signing under which id

    private func target(_ bundleID: String, _ appID: String, replacing: ManagedApp? = nil, installed: [DeviceApp] = [],
                        origins: [AppOrigin] = []) throws -> InstallRules.Target {
        try CertificateRules.target(for: bundleID, with: CertificateSample.certificate(appID), replacing: replacing,
                                    deviceApps: installed, copies: InstallRules.copies(installed, []), origins: origins,
                                    ownBundleIdentifier: Sample.ownID)
    }

    private func installed(_ bundleID: String, _ identifier: String, isSideloaded: Bool = true) -> DeviceApp {
        DeviceApp(bundleIdentifier: bundleID, name: "Kurulu", version: "1", build: "1", isSideloaded: isSideloaded,
                  applicationIdentifier: identifier)
    }

    private func kind(_ body: () throws -> InstallRules.Target) -> PhoneProblem.Kind? {
        do { _ = try body() } catch { return PhoneProblem.from(error).kind }
        return nil
    }

    @Test func keepsTheBundleIDWhenTheProfileAllowsIt() throws {
        #expect(try target("com.a", "*").bundleIdentifier == "com.a")
        #expect(try target("com.a.b", "com.a.*").bundleIdentifier == "com.a.b")
        #expect(try target("com.a", "com.a").bundleIdentifier == "com.a")
        #expect(try target("com.a", "org.b").bundleIdentifier == "org.b")
        #expect(kind { try target("com.b", "com.a.*") } == .certificate(.notForApp("com.a.")))
        #expect(kind { try target("com.a", Sample.ownID) } == .isPreen)
    }

    @Test func replacesOnlyWhatIOSWould() throws {
        let same = installed("com.a", "TEAM.*")
        #expect(try target("com.a", "*", installed: [same]).replaces?.bundleIdentifier == "com.a")
        #expect(kind { try target("com.a", "*", installed: [installed("com.a", "TEAM.com.a")]) } == .signedDifferently)
        #expect(kind { try target("com.a", "*", installed: [installed("com.a", "OTHER.com.a", isSideloaded: false)]) } == .signedDifferently)
        // Another app has the profile's only App ID.
        let taken = installed("org.b", "TEAM.org.b")
        #expect(kind { try target("com.a", "org.b", installed: [taken]) } == .certificate(.appIDTaken("Kurulu")))
        let origin = AppOrigin(installedBundleIdentifier: "org.b", bundleIdentifier: "com.a")
        #expect(try target("com.a", "org.b", installed: [taken], origins: [origin]).replaces != nil)
        // An update never becomes a second app.
        let shown = Sample.app("com.a.TEAM", days: 1)
        #expect(kind { try target("com.a", "org.b", replacing: shown) } == .signedDifferently)
    }

    @Test func aFreeAppleIDDoesNotTouchWildcardCopies() throws {
        var app = Sample.app("com.a", days: 1)
        app.applicationIdentifier = "TEAM.*"
        #expect(InstallRules.installedApp(for: "com.a", in: [app], origins: [], account: Sample.account) == nil)
        #expect(kind { try InstallRules.target(for: "com.a", replacing: app, copies: InstallRules.copies([], [app]),
                                               account: Sample.account, ownBundleIdentifier: Sample.ownID) } == .signedDifferently)
    }

    // MARK: Renewing

    @Test func onlyALaterProfileRenews() {
        func renewal(_ record: InstallRecord, _ certificates: [PhoneCertificate]) -> ManagedApp.Renewal {
            RenewalRules.apps(from: [record], installed: [], profiles: [], certificates: certificates,
                              ownBundleIdentifier: Sample.ownID)[0].renewal
        }
        let record = CertificateSample.record("com.a", days: 100)
        #expect(renewal(record, [CertificateSample.certificate(days: 200)]) == .here)
        #expect(renewal(record, [CertificateSample.certificate(days: 100)]) == .needsProfile)
        #expect(renewal(record, [CertificateSample.certificate("com.a", days: 200)]) == .needsCertificate)
        #expect(renewal(record, [CertificateSample.certificate(days: 200, serial: "CD34")]) == .needsCertificate)
        #expect(renewal(CertificateSample.record("com.a", days: 100, macCertificate: UUID()), []) == .onMac)
        #expect(renewal(CertificateSample.record("com.a", days: 100, serial: nil), []) == .onMac)
        #expect(renewal(Sample.record("com.a", days: 100), []) == .here)
    }

    @Test func theCertificateCanRunOutFirst() {
        let profiles = [InstalledProfile(applicationIdentifier: "TEAM.*", expiresAt: Sample.days(400), certificateSerials: ["0AB12"]),
                        InstalledProfile(applicationIdentifier: "TEAM.*", expiresAt: Sample.days(200), certificateSerials: ["CD34"])]
        #expect(RenewalRules.expiry(for: CertificateSample.certificate(), in: profiles) == Sample.days(300))
        #expect(RenewalRules.expiry(for: CertificateSample.certificate(serial: "CD34"), in: profiles) == Sample.days(200))
        #expect(RenewalRules.expiry(for: CertificateSample.certificate(serial: "EF"), in: profiles) == nil)
    }
}

/// Signs a real app with the library the app uses.
struct SignerTests {
    @Test func signsWithACertificate() throws {
        let binary = try Data(contentsOf: #require(Bundle.main.executableURL))
        let ipa = try SampleArchive.ipa("com.example.app", binary: binary)
        let folder = ipa.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (p12, profile, output) = (folder.appending(path: "a.p12"), folder.appending(path: "a.mobileprovision"),
                                      folder.appending(path: "signed.ipa"))
        let profileData = CertificateSample.profile("org.example.signed")
        try CertificateSample.p12.write(to: p12)
        try profileData.write(to: profile)
        let provision = AppProvision(p12URL: p12, p12Password: CertificateSample.password, profileURL: profile,
                                     bundleIdentifier: "org.example.signed", applicationIdentifier: "TEAM.org.example.signed",
                                     certificateSerial: "AB12", certificateSerials: ["AB12"])
        try PhoneSigner.sign(ipa, to: output, with: provision, options: .none)

        #expect(try IPAFile(reading: output).metadata.bundleIdentifier == "org.example.signed")
        if let copy = ProcessInfo.processInfo.environment["PREEN_SIGNED_COPY"] {
            try? FileManager.default.removeItem(atPath: copy)
            try FileManager.default.copyItem(atPath: output.path, toPath: copy)
        }
        #expect(throws: PhoneProblem.self) {
            var wrong = provision
            wrong.p12Password = "wrong"
            try PhoneSigner.sign(ipa, to: output, with: wrong, options: .none)
        }
    }

    @Test func signsWithANewNameAndIcon() throws {
        let binary = try Data(contentsOf: #require(Bundle.main.executableURL))
        let ipa = try SampleArchive.ipa("com.example.app", minimum: "99.0", families: [2], binary: binary)
        let folder = ipa.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (p12, profile, output) = (folder.appending(path: "a.p12"), folder.appending(path: "a.mobileprovision"),
                                      folder.appending(path: "signed.ipa"))
        try CertificateSample.p12.write(to: p12)
        try CertificateSample.profile("org.example.signed").write(to: profile)
        let provision = AppProvision(p12URL: p12, p12Password: CertificateSample.password, profileURL: profile,
                                     bundleIdentifier: "org.example.signed", applicationIdentifier: "TEAM.org.example.signed",
                                     certificateSerial: "AB12", certificateSerials: ["AB12"])
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 700, height: 600), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 700, height: 600))
        }
        let icon = folder.appending(path: "icon.png")
        try #require(SharedIcon.png(from: picture)).write(to: icon)
        var options = SigningOptions()
        (options.displayName, options.bundleVersion, options.iconURL) = ("Yeni Ad", "9.9", icon)
        (options.supportOlderOS, options.removeDeviceLimits, options.enableFileSharing) = (true, true, true)
        try PhoneSigner.sign(ipa, to: output, with: provision, options: options)

        let signed = try IPAFile(reading: output)
        #expect(signed.metadata.name == "Yeni Ad" && signed.metadata.version == "9.9")
        #expect(signed.metadata.minOSVersion == SigningOptions.olderOSVersion && signed.metadata.deviceFamilies == [1, 2])
        let image = try #require(signed.iconData.flatMap(UIImage.init)?.cgImage)
        #expect(image.width == 180 && image.height == 180)
    }
}
