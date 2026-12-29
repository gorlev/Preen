// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// The texts that name the device: iPads have their own in the .stringsdict files.
struct DeviceTextTests {
    @Test func turkishEndingsFollowTheDevice() {
        #expect(Device.Kind.ipad.naming(plain: "iPhone'da, iPhone'daki, iPhone'dan, iPhone'a, iPhone'u, iPhone'un, iPhone'unuza, iPhone")
                == "iPad'de, iPad'deki, iPad'den, iPad'e, iPad'i, iPad'in, iPad'inize, iPad")
        #expect(Device.Kind.ipad.naming(plain: "This iPhone’s own hotspot") == "This iPad’s own hotspot")
        #expect(Device.Kind.iphone.naming(plain: "Bu iPhone'da") == "Bu iPhone'da")
    }

    @Test(arguments: ["tr", "en", "de", "es", "fr"])
    func iPadsHaveTheSameTexts(language: String) throws {
        let folder = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        func table(_ type: String) throws -> [String: Any] {
            let data = try Data(contentsOf: URL(filePath: folder).appending(path: "Localizable.\(type)"))
            return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        let texts = try table("stringsdict").compactMapValues { ($0 as? [String: Any])?["NSStringDeviceSpecificRuleType"] as? [String: String] }
        #expect(texts.count == 28)
        for text in texts.values {
            let phone = try #require(text["other"])
            #expect(text["ipad"] == Device.Kind.ipad.naming(plain: phone))
        }
        // Nothing that names only the iPhone is left without a form for iPads.
        let rest = try table("strings").keys.filter { $0.contains("iPhone") && !$0.contains("iPad") }
        #expect(rest.isEmpty)
    }
}
