#!/usr/bin/env swift
// SPDX-License-Identifier: GPL-3.0-or-later
// Renders Preen's app icon (a squircle with a download glyph) into the asset
// catalog. Run: swift scripts/generate_appicon.swift
import AppKit

let outDir = "Preen/Resources/Assets.xcassets/AppIcon.appiconset"

func renderIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.10
    let body = rect.insetBy(dx: inset, dy: inset)
    let path = NSBezierPath(roundedRect: body, xRadius: size * 0.22, yRadius: size * 0.22)

    // Gradient background (Preen accent -> darker).
    let top = NSColor(srgbRed: 0.42, green: 0.55, blue: 0.95, alpha: 1)
    let bottom = NSColor(srgbRed: 0.30, green: 0.36, blue: 0.78, alpha: 1)
    NSGradient(starting: top, ending: bottom)!.draw(in: path, angle: -90)

    // White glyph: a downward arrow into a tray.
    let glyph = NSBezierPath()
    let cx = size / 2
    let aw = size * 0.16          // arrow half-width
    let topY = size * 0.30
    let midY = size * 0.55
    glyph.move(to: NSPoint(x: cx, y: topY))
    glyph.line(to: NSPoint(x: cx, y: midY))
    glyph.move(to: NSPoint(x: cx - aw, y: midY - aw))
    glyph.line(to: NSPoint(x: cx, y: midY))
    glyph.line(to: NSPoint(x: cx + aw, y: midY - aw))
    glyph.lineWidth = size * 0.055
    glyph.lineCapStyle = .round
    glyph.lineJoinStyle = .round
    NSColor.white.setStroke()
    glyph.stroke()

    // Tray.
    let tray = NSBezierPath()
    let trayY = size * 0.62
    let trayX = size * 0.32
    tray.move(to: NSPoint(x: trayX, y: trayY))
    tray.line(to: NSPoint(x: trayX, y: trayY - size * 0.08))
    tray.line(to: NSPoint(x: size - trayX, y: trayY - size * 0.08))
    tray.line(to: NSPoint(x: size - trayX, y: trayY))
    tray.lineWidth = size * 0.055
    tray.lineCapStyle = .round
    tray.lineJoinStyle = .round
    tray.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func write(size: Int, name: String) {
    let rep = renderIcon(size: CGFloat(size))
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    print("wrote \(name) (\(size)px)")
}

// macOS icon set: 16, 32, 128, 256, 512 at @1x and @2x.
let specs: [(Int, String)] = [
    (16, "icon_16.png"), (32, "icon_16@2x.png"),
    (32, "icon_32.png"), (64, "icon_32@2x.png"),
    (128, "icon_128.png"), (256, "icon_128@2x.png"),
    (256, "icon_256.png"), (512, "icon_256@2x.png"),
    (512, "icon_512.png"), (1024, "icon_512@2x.png"),
]
for (px, name) in specs { write(size: px, name: name) }

let contents = """
{
  "images" : [
    { "idiom" : "mac", "scale" : "1x", "size" : "16x16", "filename" : "icon_16.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "16x16", "filename" : "icon_16@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "32x32", "filename" : "icon_32.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "32x32", "filename" : "icon_32@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "128x128", "filename" : "icon_128.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "128x128", "filename" : "icon_128@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "256x256", "filename" : "icon_256.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "256x256", "filename" : "icon_256@2x.png" },
    { "idiom" : "mac", "scale" : "1x", "size" : "512x512", "filename" : "icon_512.png" },
    { "idiom" : "mac", "scale" : "2x", "size" : "512x512", "filename" : "icon_512@2x.png" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"""
try! contents.write(toFile: "\(outDir)/Contents.json", atomically: true, encoding: .utf8)
print("wrote Contents.json")
