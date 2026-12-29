// The editor: canvas, tools in the window toolbar, a grouped inspector, export.
// Circles and arrows are vector overlays drawn live; the styled image only re-renders (off the main
// thread) when the look changes, so dragging stays smooth.
import AppKit
import AVKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum Tool: Int, CaseIterable, Identifiable {
    case select, circle, arrow, crop
    var id: Self { self }
    var title: String {
        switch self {
        case .select: "Select"
        case .circle: "Circle"
        case .arrow: "Arrow"
        case .crop: "Crop"
        }
    }
    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .circle: "circle"
        case .arrow: "arrow.up.right"
        case .crop: "crop"
        }
    }
    var key: Character {
        switch self {
        case .select: "v"
        case .circle: "o"
        case .arrow: "a"
        case .crop: "c"
        }
    }
}

let markColors: [(name: String, color: Color)] = [
    ("Red", Color(red: 1.0, green: 0.23, blue: 0.19)), ("Orange", Color(red: 1.0, green: 0.58, blue: 0.0)),
    ("Yellow", Color(red: 1.0, green: 0.8, blue: 0.0)), ("Green", Color(red: 0.2, green: 0.78, blue: 0.35)),
    ("Blue", Color(red: 0.0, green: 0.48, blue: 1.0)), ("Purple", Color(red: 0.69, green: 0.32, blue: 0.87)),
    ("White", .white), ("Black", .black),
]

/// A circle or arrow. Points are normalized to the screenshot (0...1, top-left origin).
/// A circle fills the box from `a` to `b`; an arrow points from `a` to `b`.
struct Mark: Identifiable, Equatable {
    enum Kind { case circle, arrow }
    let id = UUID()
    var kind: Kind
    var a: CGPoint
    var b: CGPoint
    var color: Int
    var width: Double  // export points
}

// ---- Drawing (shared by the canvas and export) ----

struct MarkDrawing {
    var map: (CGPoint) -> CGPoint  // normalized -> target coordinates
    var k: CGFloat                 // target points per export point

    func draw(_ m: Mark, in ctx: inout GraphicsContext) {
        let a = map(m.a), b = map(m.b), w = m.width * k
        let color = markColors[max(0, min(markColors.count - 1, m.color))].color
        var c = ctx
        c.addFilter(.shadow(color: .black.opacity(0.3), radius: 2.5 * k, x: 0, y: 1 * k))
        switch m.kind {
        case .circle:
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            c.stroke(Path(ellipseIn: r.insetBy(dx: w / 2, dy: w / 2)), with: .color(color), lineWidth: w)
        case .arrow:
            c.fill(arrowPath(from: a, to: b, width: w), with: .color(color))
        }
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

let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
/// Screenshot-normalized point -> normalized within the crop, and back.
func toCrop(_ p: CGPoint, _ c: CGRect) -> CGPoint { CGPoint(x: (p.x - c.minX) / c.width, y: (p.y - c.minY) / c.height) }
func fromCrop(_ p: CGPoint, _ c: CGRect) -> CGPoint { CGPoint(x: c.minX + p.x * c.width, y: c.minY + p.y * c.height) }

/// The finished still at export size: the styled image plus marks, for ImageRenderer.
struct StillComposite: View {
    let image: CGImage
    let layout: MSLayout
    let marks: [Mark]
    let crop: CGRect
    let size: CGSize  // export points

    var body: some View {
        let k = size.width / layout.out_w
        let L = layout
        ZStack {
            Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
            SwiftUI.Canvas { ctx, _ in
                let d = MarkDrawing(map: { p in
                    let c = toCrop(p, crop)
                    return CGPoint(x: (L.x + c.x * L.w) * k, y: (L.y + c.y * L.h) * k)
                }, k: 1)
                for m in marks { d.draw(m, in: &ctx) }
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

// ---- Model ----

@MainActor
final class EditorModel: ObservableObject {
    let title: String
    let image: CGImage?
    let pixelScale: Double
    let recording: MSRecording?
    let asset: AVURLAsset?
    let track: AVAssetTrack?
    let player: AVPlayer?
    weak var window: NSWindow?

    let style = MSStyle.savedDefault()
    @Published var styleRevision = 0
    @Published var marks: [Mark] = []
    @Published var selectedID: UUID?
    @Published var tool: Tool = .select
    @Published var preview: CGImage?
    @Published var previewLayout = MSLayout()
    @Published var exportProgress: Double?
    @Published var crop = unitRect           // normalized to the screenshot, top-left origin
    @Published var zoom: CGFloat = 1         // canvas magnification; 1 fits the window
    @AppStorage("mark.color") var defaultColor = 0
    @AppStorage("mark.width") var defaultWidth = 5.0
    var viewWidth: CGFloat = 1000 { didSet { if abs(viewWidth - oldValue) > 80 { restyle() } } }
    private var exportSession: AVAssetExportSession?
    private var generation = 0
    private var pending = false

    var isVideo: Bool { recording != nil }

    init(image: CGImage, pixelScale: Double) {
        title = MSScreenshotName()
        self.image = image
        self.pixelScale = pixelScale
        recording = nil; asset = nil; track = nil; player = nil
    }

    init(recording: MSRecording, asset: AVURLAsset, track: AVAssetTrack) {
        title = recording.movieURL.deletingPathExtension().lastPathComponent
        image = nil
        pixelScale = recording.pixelScale
        self.recording = recording
        self.asset = asset
        self.track = track
        let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        p.actionAtItemEnd = .pause
        player = p
    }

    var selected: Mark? { marks.first { $0.id == selectedID } }
    var selectedIndex: Int? { marks.firstIndex { $0.id == selectedID } }

    func bind<T>(_ kp: ReferenceWritableKeyPath<MSStyle, T>) -> Binding<T> {
        Binding(get: { self.style[keyPath: kp] }, set: { self.style[keyPath: kp] = $0; self.restyle() })
    }

    /// Color and width: the selected mark's, otherwise what new marks get.
    var colorBinding: Binding<Int> {
        Binding(get: { self.selected?.color ?? self.defaultColor },
                set: { v in self.defaultColor = v; if let i = self.selectedIndex { self.marks[i].color = v } })
    }
    var widthBinding: Binding<Double> {
        Binding(get: { self.selected?.width ?? self.defaultWidth },
                set: { v in self.defaultWidth = v; if let i = self.selectedIndex { self.marks[i].width = v } })
    }

    func setTool(_ t: Tool) {
        tool = t
        if t != .select { selectedID = nil }
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        marks.removeAll { $0.id == id }
        selectedID = nil
    }

    // ---- Rendering ----

    /// The screenshot after cropping.
    var workImage: CGImage? {
        guard let image else { return nil }
        if crop == unitRect { return image }
        let W = CGFloat(image.width), H = CGFloat(image.height)
        let r = CGRect(x: crop.minX * W, y: crop.minY * H, width: crop.width * W, height: crop.height * H).integral
        return image.cropping(to: r) ?? image
    }

    func setCrop(_ r: CGRect) {
        crop = r.intersection(unitRect)
        restyle()
    }

    var exportWidth: Double { workImage.map { MSStillExportWidth($0, pixelScale, style) } ?? 1920 }

    /// The look changed: re-render once per runloop turn, off the main thread.
    func restyle() {
        styleRevision += 1
        if pending { return }
        pending = true
        DispatchQueue.main.async {
            self.pending = false
            self.render()
        }
    }

    func render() {
        if let player, let asset, let track, let recording {
            player.currentItem?.videoComposition = MSMakeComposition(asset, track, recording, style, 1920)
            if player.rate == 0 { player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) }
            return
        }
        guard let image = workImage else { return }
        generation += 1
        let gen = generation, scale = pixelScale
        let style = self.style.copy() as! MSStyle
        // About the canvas's pixel size: enough to be sharp, small enough to be quick.
        let w = min(exportWidth, max(1200, Double(viewWidth) * 2))
        DispatchQueue.global(qos: .userInteractive).async {
            var L = MSLayout()
            let img = MSRenderStill(image, scale, style, w, &L)
            DispatchQueue.main.async {
                guard gen == self.generation else { return }
                self.preview = img
                self.previewLayout = L
            }
        }
    }

    // ---- Copy / export ----

    func stillPNG() -> Data? {
        guard let image = workImage else { return nil }
        var L = MSLayout()
        guard let base = MSRenderStill(image, pixelScale, style, exportWidth, &L) else { return nil }
        if marks.isEmpty { return MSPNGData(base) }
        let r = ImageRenderer(content: StillComposite(image: base, layout: L, marks: marks, crop: crop,
                                                      size: CGSize(width: L.out_w / 2, height: L.out_h / 2)))
        r.scale = 2
        return r.cgImage.map(MSPNGData)
    }

    func copy() {
        guard let png = stillPNG() else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
    }

    func reveal() {
        if let url = recording?.movieURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func export() {
        guard let window else { return }
        let panel = NSSavePanel()
        var quality: NSPopUpButton?
        if isVideo {
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = title + ".mp4"
            let q = NSPopUpButton()
            q.addItems(withTitles: ["1080p", "1440p", "4K"])
            let acc = NSStackView(views: [NSTextField(labelWithString: "Resolution:"), q])
            acc.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
            panel.accessoryView = acc
            quality = q
        } else {
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = title + ".png"
        }
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                if self.isVideo {
                    let widths: [Double] = [1920, 2560, 3840]
                    self.exportMovie(to: url, width: widths[max(0, min(2, quality?.indexOfSelectedItem ?? 0))])
                } else {
                    do { try self.stillPNG()?.write(to: url, options: .atomic) }
                    catch { MSShowError("Couldn't save the image", error) }
                }
            }
        }
    }

    private func exportMovie(to url: URL, width: Double) {
        guard let recording, let asset, let track else { return }
        exportProgress = 0
        AppController.shared.busy += 1  // the window may close before the export finishes
        let ex = MSExportMovie(recording, asset, track, style, width, url) { error, cancelled in
            MainActor.assumeIsolated {
                AppController.shared.busy -= 1
                self.exportProgress = nil
                self.exportSession = nil
                if let error { MSShowError("Export failed", error) }
                else if !cancelled { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        exportSession = ex
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { t in
            MainActor.assumeIsolated {
                guard let s = self.exportSession else { t.invalidate(); return }
                self.exportProgress = Double(s.progress)
            }
        }
    }

    func cancelExport() { exportSession?.cancelExport() }
}

// ---- Canvas ----

struct CanvasView: View {
    @ObservedObject var m: EditorModel
    @FocusState private var focused: Bool
    @State private var mode = 0          // 0 none, 1 create, 2 move, 3 handle, 4 crop
    @State private var handleIndex = 0
    @State private var startMark: Mark?
    @State private var draft: Mark?
    @State private var cropDraft = CGRect.zero
    @State private var pinchBase: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let (ir, content) = layout(geo.size)
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    if let img = m.preview, ir.width > 0 {
                        let plain = !m.style.backgroundEnabled
                        Image(decorative: img, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: ir.width, height: ir.height)
                            .clipShape(RoundedRectangle(cornerRadius: plain ? 6 : 2, style: .continuous))
                            .shadow(color: .black.opacity(plain ? 0.25 : 0.15), radius: plain ? 18 : 10, y: 6)
                            .offset(x: ir.minX, y: ir.minY)
                    }
                    SwiftUI.Canvas { ctx, size in
                        guard ir.width > 0 else { return }
                        let d = MarkDrawing(map: { view($0, ir) }, k: ir.width / (m.exportWidth / 2))
                        var marks = ctx
                        marks.clip(to: Path(ir))
                        for mark in m.marks { d.draw(mark, in: &marks) }
                        if let draft { d.draw(draft, in: &marks) }
                        if let s = m.selected { drawSelection(s, ir, &ctx) }
                        if mode == 4, cropDraft.width > 0 { drawCrop(cropDraft, ir, size, &ctx) }
                    }
                    .allowsHitTesting(false)
                }
                .frame(width: content.width, height: content.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if mode == 0 { down(v.startLocation, ir) }
                        dragged(v.location, v.startLocation, ir)
                    }
                    .onEnded { _ in up(ir) })
                .onContinuousHover { phase in
                    if case .active = phase, m.tool != .select { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
                }
            }
            .scrollIndicators(m.zoom > 1 ? .automatic : .never)
            .simultaneousGesture(MagnifyGesture()
                .onChanged { v in
                    let base = pinchBase ?? m.zoom
                    pinchBase = base
                    m.zoom = min(max(base * v.magnification, 1), 8)
                }
                .onEnded { _ in pinchBase = nil })
            .onAppear { m.viewWidth = ir.width }
            .onChange(of: ir.width) { _, w in m.viewWidth = w }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onDeleteCommand { m.deleteSelected() }
        .onExitCommand { m.setTool(.select); m.selectedID = nil }
        .onKeyPress(characters: .letters) { press in
            guard press.modifiers.isEmpty, let c = press.characters.lowercased().first,
                  let t = Tool.allCases.first(where: { $0.key == c }) else { return .ignored }
            m.setTool(t)
            return .handled
        }
    }

    // ---- Geometry ----

    /// Where the image sits, and how big the scrollable content is (bigger than the view when zoomed in).
    private func layout(_ bounds: CGSize) -> (CGRect, CGSize) {
        let L = m.previewLayout
        guard L.out_w > 0, bounds.width > 64, bounds.height > 56 else { return (.zero, bounds) }
        let f = min((bounds.width - 64) / L.out_w, (bounds.height - 56) / L.out_h) * m.zoom
        let w = (L.out_w * f).rounded(), h = (L.out_h * f).rounded()
        let content = CGSize(width: max(bounds.width, w + 64), height: max(bounds.height, h + 56))
        return (CGRect(x: ((content.width - w) / 2).rounded(), y: ((content.height - h) / 2).rounded(), width: w, height: h), content)
    }

    private func view(_ n: CGPoint, _ ir: CGRect) -> CGPoint {
        let L = m.previewLayout, f = ir.width / L.out_w, c = toCrop(n, m.crop)
        return CGPoint(x: ir.minX + (L.x + c.x * L.w) * f, y: ir.minY + (L.y + c.y * L.h) * f)
    }

    private func norm(_ p: CGPoint, _ ir: CGRect) -> CGPoint {
        let L = m.previewLayout, f = ir.width / L.out_w
        let x = ((p.x - ir.minX) / f - L.x) / L.w, y = ((p.y - ir.minY) / f - L.y) / L.h
        return fromCrop(CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1)), m.crop)
    }

    /// The screenshot's area on screen (inside any background padding).
    private func contentRect(_ ir: CGRect) -> CGRect {
        let a = view(m.crop.origin, ir), b = view(CGPoint(x: m.crop.maxX, y: m.crop.maxY), ir)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// Circle: the four corners of its box. Arrow: tail and tip.
    private func handles(_ mk: Mark, _ ir: CGRect) -> [CGPoint] {
        let a = view(mk.a, ir), b = view(mk.b, ir)
        if mk.kind == .arrow { return [a, b] }
        return [a, CGPoint(x: b.x, y: a.y), CGPoint(x: a.x, y: b.y), b]
    }

    private func hit(_ mk: Mark, _ p: CGPoint, _ ir: CGRect) -> Bool {
        let a = view(mk.a, ir), b = view(mk.b, ir)
        let tol = max(8, mk.width * ir.width / (m.exportWidth / 2))
        switch mk.kind {
        case .circle:
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            return r.insetBy(dx: -tol, dy: -tol).contains(p)
        case .arrow:
            let dx = b.x - a.x, dy = b.y - a.y, l2 = max(dx * dx + dy * dy, 1)
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy)) <= tol
        }
    }

    private func drawSelection(_ s: Mark, _ ir: CGRect, _ ctx: inout GraphicsContext) {
        if s.kind == .circle {
            let a = view(s.a, ir), b = view(s.b, ir)
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            ctx.stroke(Path(r), with: .color(.accentColor.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        for h in handles(s, ir) {
            let r = CGRect(x: h.x - 5, y: h.y - 5, width: 10, height: 10)
            ctx.fill(Path(ellipseIn: r), with: .color(.white))
            ctx.stroke(Path(ellipseIn: r), with: .color(.accentColor), lineWidth: 1.5)
        }
    }

    /// Dim everything outside the new crop, with a rule-of-thirds grid inside, like Photos.
    private func drawCrop(_ r: CGRect, _ ir: CGRect, _ size: CGSize, _ ctx: inout GraphicsContext) {
        var outside = Path(contentRect(ir))
        outside.addRect(r)
        ctx.fill(outside, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
        var grid = Path()
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
            grid.move(to: CGPoint(x: x, y: r.minY)); grid.addLine(to: CGPoint(x: x, y: r.maxY))
            grid.move(to: CGPoint(x: r.minX, y: y)); grid.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        ctx.stroke(grid, with: .color(.white.opacity(0.45)), lineWidth: 0.5)
        ctx.stroke(Path(r), with: .color(.white), lineWidth: 1.5)
    }

    // ---- Mouse ----

    private func down(_ p: CGPoint, _ ir: CGRect) {
        focused = true
        switch m.tool {
        case .crop:
            mode = contentRect(ir).contains(p) ? 4 : -1
            cropDraft = .zero
            return
        case .circle, .arrow:
            guard contentRect(ir).contains(p) else { mode = -1; return }
            let n = norm(p, ir)
            draft = Mark(kind: m.tool == .circle ? .circle : .arrow, a: n, b: n, color: m.defaultColor, width: m.defaultWidth)
            mode = 1
            return
        case .select:
            break
        }
        if let s = m.selected {
            for (i, h) in handles(s, ir).enumerated() where hypot(p.x - h.x, p.y - h.y) <= 9 {
                mode = 3; handleIndex = i; startMark = s
                return
            }
        }
        if let hitMark = m.marks.last(where: { hit($0, p, ir) }) {
            m.selectedID = hitMark.id
            startMark = hitMark
            mode = 2
            return
        }
        m.selectedID = nil
        mode = -1
    }

    private func dragged(_ p: CGPoint, _ start: CGPoint, _ ir: CGRect) {
        let n = norm(p, ir)
        switch mode {
        case 1:
            draft?.b = n
        case 2:
            guard let s = startMark, let i = m.selectedIndex else { return }
            let o = norm(start, ir)
            var dx = n.x - o.x, dy = n.y - o.y
            dx = min(max(dx, -min(s.a.x, s.b.x)), 1 - max(s.a.x, s.b.x))
            dy = min(max(dy, -min(s.a.y, s.b.y)), 1 - max(s.a.y, s.b.y))
            m.marks[i].a = CGPoint(x: s.a.x + dx, y: s.a.y + dy)
            m.marks[i].b = CGPoint(x: s.b.x + dx, y: s.b.y + dy)
        case 3:
            guard let s = startMark, let i = m.selectedIndex else { return }
            if s.kind == .arrow {
                if handleIndex == 0 { m.marks[i].a = n } else { m.marks[i].b = n }
            } else {
                var a = s.a, b = s.b
                if handleIndex == 0 || handleIndex == 2 { a.x = n.x } else { b.x = n.x }
                if handleIndex == 0 || handleIndex == 1 { a.y = n.y } else { b.y = n.y }
                m.marks[i].a = a
                m.marks[i].b = b
            }
        case 4:
            let c = contentRect(ir)
            let q = CGPoint(x: min(max(p.x, c.minX), c.maxX), y: min(max(p.y, c.minY), c.maxY))
            cropDraft = CGRect(x: min(start.x, q.x), y: min(start.y, q.y), width: abs(q.x - start.x), height: abs(q.y - start.y))
        default:
            break
        }
    }

    private func up(_ ir: CGRect) {
        if mode == 1, let d = draft, hypot(d.b.x - d.a.x, d.b.y - d.a.y) > 0.01 {
            m.marks.append(d)
            m.setTool(.select)
            m.selectedID = d.id
        }
        if mode == 4, cropDraft.width > 12, cropDraft.height > 12 {
            let a = norm(cropDraft.origin, ir), b = norm(CGPoint(x: cropDraft.maxX, y: cropDraft.maxY), ir)
            m.setCrop(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
            m.zoom = 1
            m.setTool(.select)
        }
        mode = 0
        draft = nil
        startMark = nil
        cropDraft = .zero
    }
}

// ---- Inspector ----

struct Inspector: View {
    @ObservedObject var m: EditorModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: m.bind(\.backgroundEnabled).animation()) {
                    Text("Background")
                    Text("Gradient, padding and shadow")
                }
                if m.style.backgroundEnabled {
                    Swatches(m: m)
                    Slider(value: m.bind(\.padding), in: 0.02...0.25) { Text("Padding") }
                    Slider(value: m.bind(\.radius), in: 0...0.08) { Text("Corners") }
                    Slider(value: m.bind(\.shadow), in: 0...1) { Text("Shadow") }
                    Picker("Aspect ratio", selection: m.bind(\.aspect)) {
                        Text("Auto").tag(0.0)
                        Text("16:9").tag(16.0 / 9.0)
                        Text("4:3").tag(4.0 / 3.0)
                        Text("1:1").tag(1.0)
                        Text("9:16").tag(9.0 / 16.0)
                    }
                }
            }
            if m.isVideo {
                Section {
                    Toggle("Auto zoom", isOn: m.bind(\.autoZoom))
                    Toggle("Zoom while typing", isOn: m.bind(\.typeZoom))
                    Slider(value: m.bind(\.zoom), in: 1.2...3) { Text("Zoom") }
                    Slider(value: m.bind(\.cameraSpeed), in: 1.5...14) { Text("Zoom speed") }
                    Slider(value: m.bind(\.hold), in: 0.3...5) {
                        Text("Linger")
                        Text("How long it stays zoomed after a click")
                    }
                } header: {
                    Text("Camera")
                } footer: {
                    Text("Zooms toward your clicks and follows the cursor.")
                }
                Section("Cursor") {
                    Toggle("Show cursor", isOn: m.bind(\.showCursor))
                    Toggle("Smooth movement", isOn: m.bind(\.smoothCursor))
                    Toggle("Hide when idle", isOn: m.bind(\.hideIdleCursor))
                    Toggle("Click ripple", isOn: m.bind(\.ripple))
                    Slider(value: m.bind(\.cursorScale), in: 0.6...3) { Text("Size") }
                }
            } else {
                Section {
                    LabeledContent("Color") {
                        HStack(spacing: 6) {
                            ForEach(markColors.indices, id: \.self) { i in
                                Button { m.colorBinding.wrappedValue = i } label: {
                                    Circle()
                                        .fill(markColors[i].color)
                                        .frame(width: 16, height: 16)
                                        .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
                                        .padding(2)
                                        .overlay(Circle().strokeBorder(Color.accentColor,
                                                                       lineWidth: m.colorBinding.wrappedValue == i ? 2 : 0))
                                }
                                .buttonStyle(.plain)
                                .help(markColors[i].name)
                            }
                        }
                    }
                    Slider(value: m.widthBinding, in: 2...14) { Text("Line width") }
                } header: {
                    Text(m.selected.map { $0.kind == .circle ? "Circle" : "Arrow" } ?? "Circles and arrows")
                } footer: {
                    Text(m.selected == nil
                         ? "Pick Circle (O) or Arrow (A) in the toolbar and drag over the image. Select one to change it; ⌫ deletes."
                         : "Drag to move, drag the handles to reshape.")
                }
            }
            if !m.isVideo {
                Section {
                    LabeledContent("Zoom") {
                        HStack(spacing: 8) {
                            Text("\(Int((m.zoom * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary)
                            ControlGroup {
                                Button { m.zoom = max(1, m.zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                                Button { m.zoom = min(8, m.zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                            }
                            .fixedSize()
                        }
                    }
                    LabeledContent("Crop") {
                        Button("Reset") { m.setCrop(unitRect) }.disabled(m.crop == unitRect)
                    }
                } header: {
                    Text("Crop and zoom")
                } footer: {
                    Text("Pick Crop (C) and drag over the part to keep. Pinch or ⌘+ / ⌘− to zoom the view, ⌘0 to fit.")
                }
            }
            Section {
                LabeledContent("Use this look for new captures") {
                    Button("Save as Default") { m.style.saveAsDefault() }
                }
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
    }
}

struct Swatches: View {
    @ObservedObject var m: EditorModel
    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<MSBackgroundCount(), id: \.self) { i in
                Button { m.style.background = i; m.restyle() } label: {
                    Circle()
                        .fill(LinearGradient(colors: colors(i), startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 22, height: 22)
                        .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                        .padding(2)
                        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: m.style.background == i ? 2 : 0))
                }
                .buttonStyle(.plain)
                .help(MSBackgroundName(i))
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func colors(_ i: Int) -> [Color] {
        var v = [Double](repeating: 0, count: 6)
        MSBackgroundColors(i, &v)
        return [Color(red: v[0], green: v[1], blue: v[2]), Color(red: v[3], green: v[4], blue: v[5])]
    }
}

// ---- Window content ----

struct EditorView: View {
    @ObservedObject var m: EditorModel
    @State private var inspector = true

    var body: some View {
        Group {
            if let player = m.player {
                VideoPlayer(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
                    .padding(28)
                    .background(Color(nsColor: .underPageBackgroundColor))
            } else {
                CanvasView(m: m)
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .background {
            if !m.isVideo {
                Group {
                    Button("Zoom In") { m.zoom = min(8, m.zoom * 1.25) }.keyboardShortcut("+")
                    Button("Zoom In") { m.zoom = min(8, m.zoom * 1.25) }.keyboardShortcut("=")
                    Button("Zoom Out") { m.zoom = max(1, m.zoom / 1.25) }.keyboardShortcut("-")
                    Button("Actual Size") { m.zoom = 1 }.keyboardShortcut("0")
                }
                .opacity(0)
                .allowsHitTesting(false)
            }
        }
        .inspector(isPresented: $inspector) {
            Inspector(m: m)
                .inspectorColumnWidth(min: 260, ideal: 290, max: 360)
        }
        .toolbar {
            if !m.isVideo {
                ToolbarItem(placement: .principal) {
                    Picker("Tool", selection: Binding(get: { m.tool }, set: { m.setTool($0) })) {
                        ForEach(Tool.allCases) { t in
                            Label(t.title, systemImage: t.symbol).tag(t)
                                .help("\(t.title) (\(String(t.key).uppercased()))")
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.iconOnly)
                }
                ToolbarItem(placement: .principal) {
                    Button { m.deleteSelected() } label: { Label("Delete", systemImage: "trash") }
                        .disabled(m.selectedID == nil)
                        .help("Delete the selected mark (⌫)")
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if m.isVideo {
                    Button { m.reveal() } label: { Label("Show in Finder", systemImage: "folder") }
                        .help("Show the raw recording in Finder")
                } else {
                    Button { m.copy() } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .keyboardShortcut("c")
                        .help("Copy the image (⌘C)")
                }
                Button { m.export() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .help(m.isVideo ? "Export as MP4" : "Export as PNG")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { inspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .help("Show or hide the inspector")
            }
        }
        .sheet(isPresented: Binding(get: { m.exportProgress != nil }, set: { _ in })) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Exporting…").font(.headline)
                ProgressView(value: m.exportProgress ?? 0).frame(width: 300)
                HStack { Spacer(); Button("Cancel") { m.cancelExport() } }
            }
            .padding(20)
        }
        .navigationTitle(m.title)
        .navigationSubtitle(m.workImage.map { "\($0.width) × \($0.height)" } ?? "")
    }
}

/// Answers the Edit menu's Copy (⌘C) when nothing inside the window claims it.
final class EditorNSWindow: NSWindow {
    var onCopy: (() -> Void)?
    @objc func copy(_ sender: Any?) { onCopy?() }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(copy(_:)) ? onCopy != nil : super.validateMenuItem(item)
    }
}

@MainActor
enum EditorWindow {
    static func open(_ m: EditorModel) {
        let host = NSHostingController(rootView: EditorView(m: m))
        host.sceneBridgingOptions = [.toolbars, .title]
        let w = EditorNSWindow(contentViewController: host)
        w.onCopy = { [weak m] in m?.copy() }
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.setContentSize(NSSize(width: 1180, height: 760))
        w.center()
        w.title = m.title
        m.window = w
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { m.player?.pause() }
        }
        AppController.shared.track(w)
        m.render()
        m.player?.play()
    }
}

// ---- Selftest hook (dev.m) ----

/// One of our own windows, as the window server draws it.
@MainActor
func captureWindow(_ w: NSWindow) async -> CGImage? {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let win = content.windows.first(where: { $0.windowID == CGWindowID(w.windowNumber) }) else { return nil }
        let cfg = SCStreamConfiguration()
        cfg.width = Int(w.frame.width * w.backingScaleFactor)
        cfg.height = Int(w.frame.height * w.backingScaleFactor)
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg)
    } catch {
        return nil
    }
}

@_cdecl("MSUISelftestWindows")
public func MSUISelftestWindows(_ dir: NSString, _ shot: CGImage) {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        SettingsWindow.show()
        let m = EditorModel(image: shot, pixelScale: 1)
        m.marks = [
            Mark(kind: .circle, a: CGPoint(x: 0.24, y: 0.40), b: CGPoint(x: 0.50, y: 0.66), color: 0, width: 5),
            Mark(kind: .arrow, a: CGPoint(x: 0.80, y: 0.85), b: CGPoint(x: 0.53, y: 0.62), color: 0, width: 5),
        ]
        m.selectedID = m.marks[1].id
        m.crop = CGRect(x: 0.1, y: 0.2, width: 0.85, height: 0.75)
        EditorWindow.open(m)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.2))
        let out = URL(fileURLWithPath: dir as String)
        try? m.stillPNG()?.write(to: out.appendingPathComponent("marked.png"))
        var done = false
        Task { @MainActor in
            var n = 0
            for w in app.windows where w.isVisible {
                if let img = await captureWindow(w) {
                    try? MSPNGData(img).write(to: out.appendingPathComponent("window-\(n)-\(w.title.prefix(10).replacingOccurrences(of: " ", with: "_")).png"))
                }
                n += 1
            }
            done = true
        }
        while !done { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        for w in app.windows { w.close() }
    }
}
