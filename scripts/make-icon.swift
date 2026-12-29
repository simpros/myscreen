// Writes the MyScreen app icon as an Icon Composer bundle, assets/AppIcon.icon:
// a cursor in a viewfinder, blood-red glass on a dark tile, like the other Blood apps.
// Run: xcrun swift scripts/make-icon.swift && ./scripts/compile-icon.sh
import AppKit

let root = URL(fileURLWithPath: "assets/AppIcon.icon")
let assets = root.appendingPathComponent("Assets")

// ---- Geometry, on the 1024 tile Icon Composer fills (SVG coordinates, y down). ----

/// Viewfinder corners: four rounded L-shaped strokes, outlined so the SVG is pure fill.
func viewfinder() -> CGPath {
    let lo: CGFloat = 204, hi: CGFloat = 820, arm: CGFloat = 138, bend: CGFloat = 64, width: CGFloat = 54
    let p = CGMutablePath()
    for (x, y, dx, dy) in [(lo, lo, 1.0, 1.0), (hi, lo, -1.0, 1.0), (lo, hi, 1.0, -1.0), (hi, hi, -1.0, -1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
        p.move(to: CGPoint(x: x + dx * arm, y: y))
        p.addLine(to: CGPoint(x: x + dx * bend, y: y))
        p.addQuadCurve(to: CGPoint(x: x, y: y + dy * bend), control: CGPoint(x: x, y: y))
        p.addLine(to: CGPoint(x: x, y: y + dy * arm))
    }
    return p.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

/// A chunky pointer with softened corners, tip up-left of center so its mass sits in the middle.
func cursor() -> CGPath {
    let pts: [CGPoint] = [(0, 0), (0, 318), (78, 246), (132, 360), (188, 334), (134, 222), (236, 222)]
        .map { CGPoint(x: $0.0, y: $0.1) }
    let shape = CGMutablePath()
    shape.addLines(between: pts)
    shape.closeSubpath()
    // Fatten and round every corner: fill plus a round-joined outline of the same shape.
    let outline = shape.copy(strokingWithWidth: 44, lineCap: .round, lineJoin: .round, miterLimit: 10)
    let solid = shape.union(outline)
    var t = CGAffineTransform(translationX: 392, y: 290).scaledBy(x: 1.14, y: 1.14)
    return solid.copy(using: &t)!
}

/// CGPath -> SVG path data.
func svgPath(_ path: CGPath) -> String {
    var d = ""
    func f(_ v: CGFloat) -> String { String(format: "%.2f", v) }
    path.applyWithBlock { el in
        let e = el.pointee, p = e.points
        switch e.type {
        case .moveToPoint: d += "M\(f(p[0].x)) \(f(p[0].y))"
        case .addLineToPoint: d += "L\(f(p[0].x)) \(f(p[0].y))"
        case .addQuadCurveToPoint: d += "Q\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y))"
        case .addCurveToPoint: d += "C\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y)) \(f(p[2].x)) \(f(p[2].y))"
        case .closeSubpath: d += "Z"
        @unknown default: break
        }
    }
    return d
}

func svg(_ path: CGPath) -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\
    <path fill-rule="nonzero" fill="#ffffff" d="\(svgPath(path))"/></svg>

    """
}

/// The wallpaper: a low ember glow from the top right over near-black, under the glass.
func ember() -> Data {
    let px = 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    NSGradient(colors: [NSColor(srgbRed: 0.19, green: 0.06, blue: 0.08, alpha: 1),
                        NSColor(srgbRed: 0.05, green: 0.02, blue: 0.03, alpha: 1)])!
        .draw(in: CGRect(x: 0, y: 0, width: px, height: px), angle: -90)
    let glow = CGGradient(colorsSpace: space, colors: [
        CGColor(srgbRed: 0.62, green: 0.07, blue: 0.12, alpha: 0.85),
        CGColor(srgbRed: 0.36, green: 0.04, blue: 0.08, alpha: 0.35),
        CGColor(srgbRed: 0.20, green: 0.03, blue: 0.05, alpha: 0)] as CFArray, locations: [0, 0.45, 1])!
    let c = CGPoint(x: 900, y: 950)
    ctx.drawRadialGradient(glow, startCenter: c, startRadius: 0, endCenter: c, endRadius: 820, options: [])
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// ---- Icon Composer document. ----

func gradient(_ top: String, _ bottom: String) -> [String: Any] {
    ["linear-gradient": [top, bottom],
     "orientation": ["start": ["x": 0.5, "y": 0], "stop": ["x": 0.5, "y": 1]]]
}

func glassGroup(_ name: String, image: String, fill: [String: Any], translucency: Double, shadow: Double) -> [String: Any] {
    ["name": name,
     "layers": [["image-name": image, "name": name, "glass": true, "fill": fill,
                 "position": ["scale": 1, "translation-in-points": [0, 0]]]],
     "lighting": "combined", "specular": true,
     "shadow": ["kind": "neutral", "opacity": shadow],
     "translucency": ["enabled": true, "value": translucency]]
}

let blood = gradient("srgb:1.00000,0.44706,0.37647,1.00000", "srgb:0.93333,0.06275,0.14510,1.00000")
let dried = gradient("srgb:0.86000,0.22000,0.24000,1.00000", "srgb:0.55000,0.04000,0.10000,1.00000")
let doc: [String: Any] = [
    "color-space-for-untagged-svg-colors": "display-p3",
    "fill": gradient("srgb:0.19216,0.09804,0.11765,1.00000", "srgb:0.06275,0.02745,0.03529,1.00000"),
    "groups": [
        glassGroup("Cursor", image: "Cursor.svg", fill: blood, translucency: 0.08, shadow: 0.5),
        glassGroup("Viewfinder", image: "Viewfinder.svg", fill: dried, translucency: 0.18, shadow: 0.35),
        ["name": "Wallpaper",
         "layers": [["image-name": "Ember.png", "name": "Ember", "glass": false,
                     "position": ["scale": 1.008, "translation-in-points": [0, 0]]]],
         "specular": false, "shadow": ["kind": "none", "opacity": 0],
         "translucency": ["enabled": false, "value": 0]],
    ],
    "supported-platforms": ["squares": "shared", "circles": ["watchOS"]],
]

try? FileManager.default.removeItem(at: root)
try! FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
try! svg(cursor()).write(to: assets.appendingPathComponent("Cursor.svg"), atomically: true, encoding: .utf8)
try! svg(viewfinder()).write(to: assets.appendingPathComponent("Viewfinder.svg"), atomically: true, encoding: .utf8)
try! ember().write(to: assets.appendingPathComponent("Ember.png"))
let json = try! JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
try! json.write(to: root.appendingPathComponent("icon.json"))
print("wrote \(root.path)")
