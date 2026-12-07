// Draws the app icon and writes Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift
//
// The design: an AI chip with a sparkle (the model) wired to three app nodes with check marks
// (the apps it manages, each tested), on a deep indigo-to-teal tile.
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appendingPathComponent("Resources")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func linear(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// A four-pointed star with curved sides.
func sparkle(center c: CGPoint, radius r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let pinch = r * 0.16
    p.move(to: CGPoint(x: c.x, y: c.y + r))
    p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + pinch, y: c.y + pinch))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + pinch, y: c.y - pinch))
    p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - pinch, y: c.y - pinch))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - pinch, y: c.y + pinch))
    p.closeSubpath()
    return p
}

/// Draws the icon on a 1024-point canvas (origin bottom left).
func draw(_ ctx: CGContext) {
    // Tile, with the standard macOS icon margins and a soft shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(tilePath); ctx.setFillColor(rgb(0x2A2A7A)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    linear(ctx, [rgb(0x4B3BB5), rgb(0x2C3E9E), rgb(0x0F7C8F)], from: CGPoint(x: 300, y: 924), to: CGPoint(x: 724, y: 100))
    // A soft glow behind the chip.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [rgb(0x9FE8FF, 0.35), rgb(0x9FE8FF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 610), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 610), endRadius: 340, options: [])
    ctx.restoreGState()

    let chip = CGRect(x: 512 - 150, y: 610 - 150, width: 300, height: 300)
    let wire = rgb(0xFFFFFF, 0.85)

    // Wires from the chip's bottom edge to three app nodes.
    let nodes = [CGPoint(x: 312, y: 262), CGPoint(x: 512, y: 262), CGPoint(x: 712, y: 262)]
    let starts = [CGPoint(x: 437, y: chip.minY), CGPoint(x: 512, y: chip.minY), CGPoint(x: 587, y: chip.minY)]
    ctx.setLineWidth(22); ctx.setLineCap(.round); ctx.setStrokeColor(wire)
    for (s, n) in zip(starts, nodes) {
        let p = CGMutablePath()
        p.move(to: s)
        p.addCurve(to: CGPoint(x: n.x, y: n.y + 56), control1: CGPoint(x: s.x, y: s.y - 90), control2: CGPoint(x: n.x, y: n.y + 150))
        ctx.addPath(p); ctx.strokePath()
    }

    // Pins on the other three sides.
    ctx.setFillColor(wire)
    for i in 0..<3 {
        let offset = CGFloat(i - 1) * 75
        for r in [CGRect(x: 512 + offset - 11, y: chip.maxY - 10, width: 22, height: 58),   // top
                  CGRect(x: chip.minX - 48, y: 610 + offset - 11, width: 58, height: 22),   // left
                  CGRect(x: chip.maxX - 10, y: 610 + offset - 11, width: 58, height: 22)] { // right
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 11, cornerHeight: 11, transform: nil)); ctx.fillPath()
        }
    }

    // The chip.
    let chipPath = CGPath(roundedRect: chip, cornerWidth: 58, cornerHeight: 58, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0x0A0A40, 0.45))
    ctx.addPath(chipPath); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(chipPath); ctx.clip()
    linear(ctx, [rgb(0xFFFFFF), rgb(0xE3E9FF)], from: CGPoint(x: 512, y: chip.maxY), to: CGPoint(x: 512, y: chip.minY))
    ctx.restoreGState()
    let inner = chip.insetBy(dx: 34, dy: 34)
    ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.setStrokeColor(rgb(0x4B3BB5, 0.18)); ctx.setLineWidth(8); ctx.strokePath()

    // The AI sparkles.
    ctx.saveGState()
    let big = sparkle(center: CGPoint(x: 500, y: 598), radius: 92)
    let small = sparkle(center: CGPoint(x: 582, y: 682), radius: 38)
    ctx.addPath(big); ctx.addPath(small); ctx.clip()
    linear(ctx, [rgb(0xFFC23D), rgb(0xFF9A1F), rgb(0xF26A1B)], from: CGPoint(x: 420, y: 700), to: CGPoint(x: 600, y: 500))
    ctx.restoreGState()

    // App nodes, each with a check mark.
    for n in nodes {
        let r = CGRect(x: n.x - 58, y: n.y - 58, width: 116, height: 116)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(0x002030, 0.4))
        ctx.addEllipse(in: r); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addEllipse(in: r.insetBy(dx: 10, dy: 10)); ctx.clip()
        linear(ctx, [rgb(0x4CE07A), rgb(0x1FAF5A)], from: CGPoint(x: n.x, y: r.maxY), to: CGPoint(x: n.x, y: r.minY))
        ctx.restoreGState()
        let check = CGMutablePath()
        check.move(to: CGPoint(x: n.x - 24, y: n.y + 2))
        check.addLine(to: CGPoint(x: n.x - 6, y: n.y - 17))
        check.addLine(to: CGPoint(x: n.x + 26, y: n.y + 20))
        ctx.addPath(check)
        ctx.setStrokeColor(rgb(0xFFFFFF)); ctx.setLineWidth(15); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    draw(ctx)
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try png(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try png(size: 1024).write(to: resources.appendingPathComponent("AppIcon-1024.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
