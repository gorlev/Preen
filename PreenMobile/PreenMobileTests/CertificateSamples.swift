// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import Preen

/// Throwaway certificates and profiles.
enum CertificateSample {
    static let password = "pärola"
    static let identity = TestIdentity(name: "Test Certificate", serial: 0xAB12, expiresAt: Sample.days(300))
    static let other = TestIdentity(name: "Other", serial: 0xCD34, expiresAt: Sample.days(300))
    static let p12 = identity.p12(withPassword: password, hasKey: true)

    static func profile(_ appID: String = "*", days: Double = 200, devices: [String]? = ["PHONE"], isForAll: Bool = false,
                        platforms: [String] = ["iOS"], entitlements: [String: Any] = [:], for identity: TestIdentity = identity) -> Data {
        var plist: [String: Any] = [
            "Name": "Test Profile", "TeamIdentifier": ["TEAM"], "TeamName": "Test", "Platform": platforms,
            "ExpirationDate": Sample.days(days), "DeveloperCertificates": [identity.certificate],
            "Entitlements": ["application-identifier": "TEAM.\(appID)", "com.apple.developer.team-identifier": "TEAM",
                             "get-task-allow": false].merging(entitlements) { $1 },
        ]
        if let devices { plist["ProvisionedDevices"] = devices }
        if isForAll { plist["ProvisionsAllDevices"] = true }
        let content = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        return identity.signedMessage(content ?? Data())
    }

    static func certificate(_ appID: String = "*", days: Double = 200, serial: String = "AB12") -> PhoneCertificate {
        PhoneCertificate(name: "Test Profile", commonName: "Test Certificate", serial: serial,
                         applicationIdentifier: "TEAM.\(appID)", profileExpiresAt: Sample.days(days),
                         certificateExpiresAt: Sample.days(300))
    }

    /// An app signed with the certificate.
    static func record(_ bundleID: String, appID: String = "*", days: Double, serial: String? = "AB12",
                       macCertificate: UUID? = nil) -> InstallRecord {
        var record = Sample.record(bundleID, days: days, mode: .certificate, serial: serial)
        record.applicationIdentifier = "TEAM.\(appID)"
        record.certificateID = macCertificate
        return record
    }
}
