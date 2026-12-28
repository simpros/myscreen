// Draws the MyScreen app icon and writes assets/AppIcon.icns.  Run: xcrun swift scripts/make-icon.swift
import AppKit

func draw(_ px: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = px / 1024
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s, y: s)
    // Squircle body on the macOS icon grid (824 pt inside 1024, soft drop shadow).
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); shape.fill()
    ctx.restoreGState()
    shape.addClip()
    NSGradient(colors: [NSColor(red: 0.20, green: 0.16, blue: 0.55, alpha: 1), NSColor(red: 0.43, green: 0.27, blue: 0.95, alpha: 1),
                        NSColor(red: 0.95, green: 0.35, blue: 0.55, alpha: 1)])!.draw(in: body, angle: 60)
    // Top sheen.
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)])!
        .draw(in: CGRect(x: 100, y: 560, width: 824, height: 364), angle: -90)
    // Viewfinder corners.
    let v = body.insetBy(dx: 190, dy: 190), arm: CGFloat = 120
    let corners = NSBezierPath()
    for (x, y, dx, dy) in [(v.minX, v.minY, 1.0, 1.0), (v.maxX, v.minY, -1.0, 1.0), (v.minX, v.maxY, 1.0, -1.0), (v.maxX, v.maxY, -1.0, -1.0)] {
        corners.move(to: CGPoint(x: x + dx * arm, y: y))
        corners.line(to: CGPoint(x: x + dx * 28, y: y))
        corners.curve(to: CGPoint(x: x, y: y + dy * 28), controlPoint1: CGPoint(x: x, y: y), controlPoint2: CGPoint(x: x, y: y))
        corners.line(to: CGPoint(x: x, y: y + dy * arm))
    }
    corners.lineWidth = 44; corners.lineCapStyle = .round; corners.lineJoinStyle = .round
    NSColor.white.setStroke(); corners.stroke()
    // Record dot with a white ring.
    let c = CGPoint(x: body.midX, y: body.midY), r: CGFloat = 92
    NSColor.white.setFill(); NSBezierPath(ovalIn: CGRect(x: c.x - r - 22, y: c.y - r - 22, width: 2 * (r + 22), height: 2 * (r + 22))).fill()
    NSColor(red: 1.0, green: 0.23, blue: 0.25, alpha: 1).setFill(); NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let set = URL(fileURLWithPath: "build/AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
        try! draw(CGFloat(size * scale)).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
