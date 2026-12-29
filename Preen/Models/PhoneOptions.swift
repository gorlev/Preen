// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// The signing options Preen on the iPhone can set too, and the icons that go
/// with them. Both apps compile this file.
extension SigningOptions {
    private static let phoneTexts: [WritableKeyPath<SigningOptions, String>] = [\.displayName, \.bundleVersion]
    private static let phoneSwitches: [WritableKeyPath<SigningOptions, Bool>] = [
        \.supportOlderOS, \.removeDeviceLimits, \.enableFileSharing, \.removeExtensions, \.signsForNotifications,
    ]

    /// How many of them are set.
    var phoneChangeCount: Int {
        Self.phoneTexts.filter { !trimmed(self[keyPath: $0]).isEmpty }.count
            + Self.phoneSwitches.filter { self[keyPath: $0] }.count + (iconID == nil ? 0 : 1)
    }

    /// These options with everything the phone can set taken from `other`.
    /// Tweaks, entitlements, the bundle id and Info.plist keys stay.
    func takingPhoneOptions(from other: SigningOptions) -> SigningOptions {
        var copy = self
        for path in Self.phoneTexts { copy[keyPath: path] = trimmed(other[keyPath: path]) }
        for path in Self.phoneSwitches { copy[keyPath: path] = other[keyPath: path] }
        copy.iconID = other.iconID
        if other.iconID == nil { copy.iconURL = nil }
        return copy
    }

    /// These options with what differs between `old` and `new`, for changes
    /// that were made before it was known what they apply to.
    func applyingPhoneChanges(from old: SigningOptions, to new: SigningOptions) -> SigningOptions {
        var copy = self
        for path in Self.phoneTexts where old[keyPath: path] != new[keyPath: path] { copy[keyPath: path] = new[keyPath: path] }
        for path in Self.phoneSwitches where old[keyPath: path] != new[keyPath: path] { copy[keyPath: path] = new[keyPath: path] }
        if old.iconID != new.iconID { (copy.iconID, copy.iconURL) = (new.iconID, nil) }
        return copy
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The picture of a custom icon on its way between the Mac and the phone.
struct SharedIcon: Codable, Hashable, Sendable {
    /// See `SigningOptions.iconID`.
    var id: String
    var png: Data

    /// Several times what iOS shows, and small enough to be sent.
    static let pixels = 512
    /// Far more than a picture of that size takes.
    static let sizeLimit = 4 << 20

    static func id(of file: Data) -> String {
        SHA256.hash(data: file).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Ids become file names, and they come from another device.
    static func isID(_ text: String) -> Bool { text.count == 32 && text.allSatisfy { "0123456789abcdef".contains($0) } }

    var isValid: Bool {
        guard Self.isID(id), png.count <= Self.sizeLimit, let source = CGImageSourceCreateWithData(png as CFData, nil) else { return false }
        return CGImageSourceGetType(source) as String? == "public.png" && CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    /// The middle of a picture as a square PNG of at most `pixels`, without
    /// transparency, as signing would draw it. Nil for what is not a picture.
    static func png(from picture: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(picture as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (facts[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (facts[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, min(width, height) >= 1 else { return nil }
        let side = min(Double(pixels), min(width, height))
        // Reduced while it is read: photos are large.
        let longest = min((side * max(width, height) / min(width, height)).rounded(.up), 8_192)
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: longest] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: Int(side), height: Int(side))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(frame)
        context.interpolationQuality = .high
        let scale = max(frame.width / CGFloat(image.width), frame.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.draw(image, in: CGRect(x: (frame.width - size.width) / 2, y: (frame.height - size.height) / 2,
                                       width: size.width, height: size.height))
        let data = NSMutableData()
        guard let result = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, result, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
