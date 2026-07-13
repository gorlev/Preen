#!/usr/bin/env swift
// SPDX-License-Identifier: GPL-3.0-or-later
// Renders Preen's app icon — a light squircle with a white signature stroke,
// evoking code signing — into the asset catalog.
// Run: swift scripts/generate_appicon.swift
import AppKit

let outDir = "Preen/Resources/Assets.xcassets/AppIcon.appiconset"

/// Returns the "signature" SF Symbol filled with `color` at the given point size.
func signatureGlyph(pointSize: CGFloat, color: NSColor) -> NSImage {
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
    let symbol = NSImage(systemSymbolName: "signature", accessibilityDescription: nil)!
        .withSymbolConfiguration(config)!
    let tinted = NSImage(size: symbol.size)
    tinted.lockFocus()
    symbol.draw(in: NSRect(origin: .zero, size: symbol.size))
    color.set()
    NSRect(origin: .zero, size: symbol.size).fill(using: .sourceAtop)
    tinted.unlockFocus()
    return tinted
}

func renderIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.10
    let body = rect.insetBy(dx: inset, dy: inset)
    let squircle = NSBezierPath(roundedRect: body, xRadius: size * 0.225, yRadius: size * 0.225)

    // Soft, light accent gradient.
    let top = NSColor(srgbRed: 0.56, green: 0.66, blue: 0.98, alpha: 1)
    let bottom = NSColor(srgbRed: 0.44, green: 0.53, blue: 0.93, alpha: 1)
    NSGradient(starting: top, ending: bottom)!.draw(in: squircle, angle: -90)

    // Subtle top highlight for a light, glassy feel.
    NSGraphicsContext.current?.saveGraphicsState()
    squircle.setClip()
    let highlight = NSGradient(colors: [NSColor(white: 1, alpha: 0.28), NSColor(white: 1, alpha: 0)])!
    highlight.draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
    NSGraphicsContext.current?.restoreGraphicsState()

    // White signature stroke, centred, with a soft shadow.
    let glyph = signatureGlyph(pointSize: size * 0.42, color: .white)
    let gs = glyph.size
    let gr = NSRect(x: (size - gs.width) / 2, y: (size - gs.height) / 2 - size * 0.01,
                    width: gs.width, height: gs.height)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.18)
    shadow.shadowBlurRadius = size * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.008)
    NSGraphicsContext.current?.saveGraphicsState()
    shadow.set()
    glyph.draw(in: gr)
    NSGraphicsContext.current?.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func write(size: Int, name: String) {
    let rep = renderIcon(size: CGFloat(size))
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    print("wrote \(name) (\(size)px)")
}

let specs: [(Int, String)] = [
    (16, "icon_16.png"), (32, "icon_16@2x.png"),
    (32, "icon_32.png"), (64, "icon_32@2x.png"),
    (128, "icon_128.png"), (256, "icon_128@2x.png"),
    (256, "icon_256.png"), (512, "icon_256@2x.png"),
    (512, "icon_512.png"), (1024, "icon_512@2x.png"),
]
for (px, name) in specs { write(size: px, name: name) }
print("done")
