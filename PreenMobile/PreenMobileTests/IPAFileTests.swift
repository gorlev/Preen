// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import UIKit
@testable import Preen

struct IPAFileTests {
    @Test func readsTheAppAndItsIcon() throws {
        let icon = UIGraphicsImageRenderer(size: .init(width: 8, height: 8)).pngData { $0.fill(.init(x: 0, y: 0, width: 8, height: 8)) }
        let url = try SampleArchive.ipa(minimum: "16.1", extra: [
            .init(name: "Payload/App.app/Icon60@2x.png", data: icon),
            .init(name: "Payload/App.app/Icon60@3x.png", data: Data(repeating: 7, count: 5000)),
        ])
        let file = try IPAFile(reading: url)
        #expect(file.metadata.bundleIdentifier == "com.example.app")
        #expect(file.metadata.version == "2")
        #expect(file.metadata.minOSVersion == "16.1")
        #expect(file.metadata.deviceFamilies == [1])
        #expect(!file.isEncrypted)
        // The larger one is not an image.
        #expect(file.iconData == icon)
        #expect(file.unpackedSize > 200_000 && file.size > 0)
    }

    @Test func seesEncryption() throws {
        #expect(try IPAFile(reading: SampleArchive.ipa(isEncrypted: true)).isEncrypted)
    }

    @Test func findsTheCodeForPhones() {
        func big(_ values: [UInt32]) -> Data { values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        } }
        let fat = big([0xcafe_babe, 2, 12, 9, 0x4000, 1, 14, 0x0100_000c, 0, 0x8000, 1, 14])
        #expect(IPAFile.armSliceOffset(fat) == 0x8000)
        #expect(IPAFile.armSliceOffset(SampleArchive.executable(isEncrypted: false)) == 0)
        #expect(IPAFile.armSliceOffset(Data()) == 0)
    }

    @Test func refusesDamagedFiles() throws {
        let url = try SampleArchive.ipa()
        let data = try Data(contentsOf: url)
        for broken in [Data(), Data("not a zip".utf8), data.prefix(data.count / 2), Data(data.dropFirst(500))] {
            try broken.write(to: url)
            #expect(throws: PhoneProblem.self) { try IPAFile(reading: url) }
        }
    }

    @Test func survivesDamageAnywhere() throws {
        let url = try SampleArchive.ipa()
        let data = try Data(contentsOf: url)
        for offset in (data.count - 400) ..< data.count {
            var broken = data
            broken[offset] = 0xff
            try broken.write(to: url)
            _ = try? IPAFile(reading: url)
        }
    }
}
