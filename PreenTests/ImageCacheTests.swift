// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Preen

/// The picture cache: a loaded picture is served from memory afterwards.
/// Uses a data: address, so nothing touches the network or the disk.
@Suite("Image cache")
struct ImageCacheTests {
    /// A 1×1 PNG.
    static let pixel = URL(string: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    @Test func loadedPictureIsKeptInMemory() async {
        let image = await ImageCache.shared.image(for: Self.pixel)
        #expect(image != nil)
        #expect(ImageCache.shared.cachedImage(for: Self.pixel) != nil)
    }

    @Test func brokenPictureYieldsNil() async {
        let broken = URL(string: "data:image/png;base64,AAAA")!
        #expect(await ImageCache.shared.image(for: broken) == nil)
        #expect(ImageCache.shared.cachedImage(for: broken) == nil)
    }
}
