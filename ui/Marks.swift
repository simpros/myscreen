// Screenshot annotations: the tools, the mark model, and drawing shared by the live canvas and export.
import AppKit
import SwiftUI

enum Tool: Int, CaseIterable, Identifiable {
    case select, rect, circle, arrow, text, step, redact, spotlight, crop
    var id: Self { self }
    var title: String {
        switch self {
        case .select: "Select"
        case .rect: "Rectangle"
        case .circle: "Circle"
        case .arrow: "Arrow"
        case .text: "Text"
        case .step: "Numbered Step"
        case .redact: "Redact"
        case .spotlight: "Spotlight"
        case .crop: "Crop"
        }
    }
    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .rect: "rectangle"
        case .circle: "circle"
        case .arrow: "arrow.up.right"
        case .text: "textformat"
        case .step: "1.circle"
        case .redact: "eye.slash"
        case .spotlight: "flashlight.on.fill"
        case .crop: "crop"
        }
    }
    var key: Character {
        switch self {
        case .select: "v"
        case .rect: "r"
        case .circle: "o"
        case .arrow: "a"
        case .text: "t"
        case .step: "n"
        case .redact: "b"
        case .spotlight: "s"
        case .crop: "c"
        }
    }
    /// The mark this tool draws, if any.
    var kind: Mark.Kind? {
        switch self {
        case .rect: .rect
        case .circle: .circle
        case .arrow: .arrow
        case .text: .text
        case .step: .step
        case .redact: .redact
        case .spotlight: .spotlight
        case .select, .crop: nil
        }
    }
    var help: String { "\(title) (\(String(key).uppercased()))" }
}

let markColors: [(name: String, color: Color)] = [
    ("Red", Color(red: 1.0, green: 0.23, blue: 0.19)), ("Orange", Color(red: 1.0, green: 0.58, blue: 0.0)),
    ("Yellow", Color(red: 1.0, green: 0.8, blue: 0.0)), ("Green", Color(red: 0.2, green: 0.78, blue: 0.35)),
    ("Blue", Color(red: 0.0, green: 0.48, blue: 1.0)), ("Purple", Color(red: 0.69, green: 0.32, blue: 0.87)),
    ("White", .white), ("Black", .black),
]

/// An annotation. Points are normalized to the screenshot (0...1, top-left origin).
/// Box kinds (rect, circle, redact, spotlight) fill the box from `a` to `b`; an arrow points from `a` to `b`;
/// text hangs from its top-left corner `a`; a step badge is centered on `a`.
struct Mark: Identifiable, Equatable {
    enum Kind: Equatable {
        case circle, arrow, rect, text, step, redact, spotlight
        var title: String {
            switch self {
            case .circle: "Circle"
            case .arrow: "Arrow"
            case .rect: "Rectangle"
            case .text: "Text"
            case .step: "Numbered Step"
            case .redact: "Redaction"
            case .spotlight: "Spotlight"
            }
        }
        var isBox: Bool { self == .circle || self == .rect || self == .redact || self == .spotlight }
        /// Drawn under everything else, in this order.
        var layer: Int { self == .redact ? 0 : self == .spotlight ? 1 : 2 }
    }
    var id = UUID()
    var kind: Kind
    var a: CGPoint
    var b: CGPoint
    var color: Int
    var width: Double  // line width, export points
    /// rect: 0 outline, 1 filled, 2 highlighter. redact: 0 pixelate, 1 blur. spotlight: 0 rectangle, 1 ellipse.
    var variant = 0
    var text = ""
    var size = 28.0    // text and step badges: font size, export points

    var box: CGRect { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)) }
}

/// Step badges number themselves in the order they were placed.
func stepNumbers(_ marks: [Mark]) -> [UUID: Int] {
    var n = 0, out: [UUID: Int] = [:]
    for m in marks where m.kind == .step { n += 1; out[m.id] = n }
    return out
}

func markFont(_ size: CGFloat) -> NSFont {
    let f = NSFont.systemFont(ofSize: max(size, 1), weight: .bold)
    return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: max(size, 1)) } ?? f
}

/// Text size in target points (`k` target points per export point).
func textSize(_ m: Mark, k: CGFloat) -> CGSize {
    let s = (m.text.isEmpty ? " " : m.text) as NSString
    let r = s.boundingRect(with: CGSize(width: 1e6, height: 1e6), options: [.usesLineFragmentOrigin],
                           attributes: [.font: markFont(m.size * k)])
    return CGSize(width: ceil(r.width), height: ceil(r.height))
}

/// White or black: whichever makes the color stand off the screenshot.
func haloColor(_ color: Int) -> Color {
    let name = markColors[max(0, min(markColors.count - 1, color))].name
    return name == "White" || name == "Yellow" ? .black.opacity(0.85) : .white
}

func stepDiameter(_ m: Mark, k: CGFloat) -> CGFloat { m.size * 1.25 * k }

// ---- Drawing ----

struct MarkDrawing {
    var map: (CGPoint) -> CGPoint  // normalized -> target coordinates
    var k: CGFloat                 // target points per export point
    var content: Path              // the screenshot's area (with its rounded corners), in target coordinates
    var base: (image: CGImage, rect: CGRect)?  // the image under the marks, for the highlighter
    /// Live preview only: the whole image pixelated / blurred, clipped to each redaction.
    /// The export bakes redactions into the pixels instead and leaves these nil.
    var redacted: [Int: CGImage]? = nil

    func color(_ m: Mark) -> Color { markColors[max(0, min(markColors.count - 1, m.color))].color }

    func rect(_ m: Mark) -> CGRect {
        let a = map(m.a), b = map(m.b)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// Everything, layered: redactions, then the spotlight dim, then the rest in the order drawn.
    func drawAll(_ marks: [Mark], hiding: UUID? = nil, in ctx: inout GraphicsContext) {
        if let redacted {
            for m in marks where m.kind == .redact {
                var c = ctx
                c.clip(to: Path(rect(m)))
                if let img = redacted[m.variant], let base {
                    c.draw(Image(decorative: img, scale: 1).interpolation(.high), in: base.rect)
                } else {
                    c.fill(Path(rect(m)), with: .color(Color(white: 0.55)))  // until the overlay renders
                }
            }
        }
        let spots = marks.filter { $0.kind == .spotlight }
        if !spots.isEmpty {
            ctx.drawLayer { l in
                l.fill(content, with: .color(.black.opacity(0.55)))
                l.blendMode = .destinationOut
                for s in spots { l.fill(spotPath(s), with: .color(.black)) }
            }
        }
        let numbers = stepNumbers(marks)
        for m in marks where m.kind.layer == 2 && m.id != hiding { draw(m, number: numbers[m.id] ?? 1, in: &ctx) }
    }

    func spotPath(_ m: Mark) -> Path {
        let r = rect(m)
        return m.variant == 1 ? Path(ellipseIn: r) : Path(roundedRect: r, cornerRadius: min(10 * k, r.width / 4, r.height / 4), style: .continuous)
    }

    func draw(_ m: Mark, number: Int, in ctx: inout GraphicsContext) {
        let a = map(m.a), b = map(m.b), w = m.width * k
        let color = color(m)
        var c = ctx
        c.addFilter(.shadow(color: .black.opacity(0.3), radius: 2.5 * k, x: 0, y: 1 * k))
        switch m.kind {
        case .circle:
            let r = rect(m)
            c.stroke(Path(ellipseIn: r.insetBy(dx: w / 2, dy: w / 2)), with: .color(color), lineWidth: w)
        case .arrow:
            c.fill(arrowPath(from: a, to: b, width: w), with: .color(color))
        case .rect:
            let r = rect(m)
            let shape = Path(roundedRect: r.insetBy(dx: w / 2, dy: w / 2), cornerRadius: w * 0.8, style: .continuous)
            switch m.variant {
            case 2:  // highlighter: multiplies, so text under it stays crisp
                var h = ctx
                h.clip(to: Path(roundedRect: r, cornerRadius: 3 * k, style: .continuous))
                if let base {
                    h.draw(Image(decorative: base.image, scale: 1).interpolation(.high), in: base.rect)
                    h.blendMode = .multiply
                    h.fill(Path(r), with: .color(color.opacity(0.55)))
                } else {
                    h.fill(Path(r), with: .color(color.opacity(0.35)))
                }
            case 1:
                c.fill(Path(roundedRect: r, cornerRadius: w * 0.8 + w / 2, style: .continuous), with: .color(color.opacity(0.22)))
                c.stroke(shape, with: .color(color), lineWidth: w)
            default:
                c.stroke(shape, with: .color(color), lineWidth: w)
            }
        case .text:
            drawText(m, at: a, in: &ctx)
        case .step:
            let d = stepDiameter(m, k: k)
            let r = CGRect(x: a.x - d / 2, y: a.y - d / 2, width: d, height: d)
            c.fill(Path(ellipseIn: r), with: .color(color))
            ctx.stroke(Path(ellipseIn: r.insetBy(dx: d * 0.04, dy: d * 0.04)), with: .color(.white), lineWidth: d * 0.08)
            let fg: Color = markColors[m.color].name == "White" || markColors[m.color].name == "Yellow" ? .black : .white
            let t = ctx.resolve(Text("\(number)").font(Font(markFont(d * (number > 9 ? 0.46 : 0.56)))).foregroundColor(fg))
            ctx.draw(t, at: CGPoint(x: a.x, y: a.y), anchor: .center)
        case .redact, .spotlight:
            break
        }
    }

    func drawText(_ m: Mark, at p: CGPoint, in ctx: inout GraphicsContext) {
        guard !m.text.isEmpty else { return }
        let font = Font(markFont(m.size * k))
        let halo = ctx.resolve(Text(m.text).font(font).foregroundColor(haloColor(m.color)))
        let fill = ctx.resolve(Text(m.text).font(font).foregroundColor(color(m)))
        // A halo all around: the text reads on any background.
        let r = max(1, m.size * k * 0.09)
        var h = ctx
        h.addFilter(.shadow(color: .black.opacity(0.25), radius: r, x: 0, y: r * 0.3))
        h.drawLayer { l in
            for i in 0..<16 {
                let t = Double(i) / 16 * 2 * .pi
                l.draw(halo, at: CGPoint(x: p.x + cos(t) * r, y: p.y + sin(t) * r), anchor: .topLeading)
            }
        }
        ctx.draw(fill, at: p, anchor: .topLeading)
    }

    func arrowPath(from a: CGPoint, to b: CGPoint, width w: CGFloat) -> Path {
        let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 0.001)
        let ux = dx / len, uy = dy / len, nx = -uy, ny = ux
        let head = min(w * 5, len * 0.6), half = head * 0.6
        let base = CGPoint(x: b.x - ux * head, y: b.y - uy * head)
        var p = Path()
        // Shaft: tapers slightly from the tail, joins the head.
        p.move(to: CGPoint(x: a.x + nx * w * 0.5, y: a.y + ny * w * 0.5))
        p.addLine(to: CGPoint(x: base.x + nx * w / 2, y: base.y + ny * w / 2))
        p.addLine(to: CGPoint(x: base.x + nx * half, y: base.y + ny * half))
        p.addLine(to: b)
        p.addLine(to: CGPoint(x: base.x - nx * half, y: base.y - ny * half))
        p.addLine(to: CGPoint(x: base.x - nx * w / 2, y: base.y - ny * w / 2))
        p.addLine(to: CGPoint(x: a.x - nx * w * 0.5, y: a.y - ny * w * 0.5))
        p.closeSubpath()
        return p
    }
}

/// The redaction boxes for MSRenderStillMarked, normalized to the cropped image.
func redactionData(_ marks: [Mark], crop: CGRect) -> Data? {
    var v: [Double] = []
    for m in marks where m.kind == .redact {
        let r = m.box
        let o = toCrop(r.origin, crop)
        v += [o.x, o.y, r.width / crop.width, r.height / crop.height, Double(m.variant)]
    }
    return v.isEmpty ? nil : v.withUnsafeBufferPointer { Data(buffer: $0) }
}

/// The screenshot's area as the renderer rounds it: all corners, or only the bottom ones below a title bar.
func contentPath(_ r: CGRect, _ style: MSStyle) -> Path {
    guard style.backgroundEnabled else { return Path(r) }
    let radius = style.radius * min(r.width, r.height)
    if style.windowFrame {
        return UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .circular).path(in: r)
    }
    return Path(roundedRect: r, cornerRadius: radius, style: .circular)
}
