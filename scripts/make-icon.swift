#!/usr/bin/env swift
// Renders the QuickConv app icon into Resources/AppIcon.icns.
// Run from the project folder: swift scripts/make-icon.swift
import AppKit

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // macOS icon grid: 824 pt rounded tile centered in 1024, soft drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x000000, 0.35).cgColor)
    rgb(0x3B2BD6).setFill()
    shape.fill()
    ctx.restoreGState()

    ctx.saveGState()
    shape.addClip()
    NSGradient(colors: [rgb(0x2B2FD8), rgb(0x6A3BF2), rgb(0xE0489B)], atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
        .draw(in: tile, angle: -55)
    // light from the top left
    NSGradient(colors: [rgb(0xFFFFFF, 0.38), rgb(0xFFFFFF, 0)])!
        .draw(fromCenter: CGPoint(x: 290, y: 820), radius: 0, toCenter: CGPoint(x: 290, y: 820), radius: 560, options: [])

    // the wheel: a ring of bubbles, one of them "selected"
    let c = CGPoint(x: 512, y: 512)
    for i in 0..<8 {
        let a = Double(i) * .pi / 4
        let p = CGPoint(x: c.x + 292 * CGFloat(sin(a)), y: c.y + 292 * CGFloat(cos(a)))
        let r: CGFloat = i == 1 ? 62 : 48
        let dot = NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        rgb(0xFFFFFF, i == 1 ? 0.97 : 0.26).setFill()
        dot.fill()
        rgb(0xFFFFFF, 0.45).setStroke()
        dot.lineWidth = 3
        dot.stroke()
    }

    // center glass orb with the convert arrows
    let orb = NSBezierPath(ovalIn: CGRect(x: c.x - 196, y: c.y - 196, width: 392, height: 392))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: rgb(0x1A1060, 0.45).cgColor)
    rgb(0xFFFFFF).setFill()
    orb.fill()
    ctx.restoreGState()
    ctx.saveGState()
    orb.addClip()
    NSGradient(colors: [rgb(0xFFFFFF), rgb(0xE6E1FF)])!.draw(in: orb.bounds, angle: -90)
    ctx.restoreGState()

    let config = NSImage.SymbolConfiguration(pointSize: 200, weight: .bold)
    let symbol = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)!
        .withSymbolConfiguration(config)!
    let tinted = NSImage(size: symbol.size, flipped: false) { r in
        symbol.draw(in: r)
        NSGradient(colors: [rgb(0x4A2FE8), rgb(0xB03FD0)])!.draw(in: r, angle: -60)
        return true
    }
    // keep only the gradient where the symbol is
    let masked = NSImage(size: symbol.size, flipped: false) { r in
        tinted.draw(in: r)
        symbol.draw(in: r, from: .zero, operation: .destinationIn, fraction: 1)
        return true
    }
    let s = symbol.size
    masked.draw(in: CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height))
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("QuickConv.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try render(px).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
try fm.createDirectory(at: URL(fileURLWithPath: "Resources"), withIntermediateDirectories: true)
try render(1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "Resources/AppIcon-1024.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "Resources/AppIcon.icns" : "iconutil failed")
