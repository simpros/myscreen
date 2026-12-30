// The editor: canvas, tools in the window toolbar, a grouped inspector, export.
// Marks (Marks.swift) are vector overlays drawn live; the styled image only re-renders (off the main
// thread) when the look changes, so dragging stays smooth. Every change to marks, crop and look is undoable.
import AppKit
import AVKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
/// Screenshot-normalized point -> normalized within the crop, and back.
func toCrop(_ p: CGPoint, _ c: CGRect) -> CGPoint { CGPoint(x: (p.x - c.minX) / c.width, y: (p.y - c.minY) / c.height) }
func fromCrop(_ p: CGPoint, _ c: CGRect) -> CGPoint { CGPoint(x: c.minX + p.x * c.width, y: c.minY + p.y * c.height) }

/// The finished still at export size: the styled image plus marks, for ImageRenderer.
/// Redactions are already in `image`'s pixels.
struct StillComposite: View {
    let image: CGImage
    let layout: MSLayout
    let marks: [Mark]
    let crop: CGRect
    let style: MSStyle
    let size: CGSize  // export points

    var body: some View {
        let k = size.width / layout.out_w
        let L = layout
        SwiftUI.Canvas { ctx, _ in
            let full = CGRect(origin: .zero, size: size)
            ctx.draw(Image(decorative: image, scale: 1), in: full)
            let d = MarkDrawing(map: { p in
                let c = toCrop(p, crop)
                return CGPoint(x: (L.x + c.x * L.w) * k, y: (L.y + c.y * L.h) * k)
            }, k: 1, content: contentPath(CGRect(x: L.x * k, y: L.y * k, width: L.w * k, height: L.h * k), style),
               base: (image, full))
            d.drawAll(marks, in: &ctx)
        }
        .frame(width: size.width, height: size.height)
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
    private(set) var video: VideoModel?  // the timeline and its edits (VideoEditor.swift)
    weak var window: NSWindow? { didSet { video?.window = window } }

    var style = MSStyle.savedDefault()
    @Published var styleRevision = 0
    @Published var marks: [Mark] = [] {
        didSet { ensureOverlays() }
    }
    @Published var selectedID: UUID?
    @Published var tool: Tool = .select
    @Published var preview: CGImage?
    @Published var previewLayout = MSLayout()
    @Published var exportProgress: Double?
    @Published var crop = unitRect           // normalized to the screenshot, top-left origin
    @Published var zoom: CGFloat = 1         // canvas magnification; 1 fits the window
    @Published var editingID: UUID?         // the text mark being typed into
    /// The whole preview pixelated (0) / blurred (1): the live look of redactions.
    @Published var redactOverlays: [Int: CGImage] = [:]
    @AppStorage("mark.color") var defaultColor = 0
    @AppStorage("mark.width") var defaultWidth = 5.0
    @AppStorage("mark.rectStyle") var defaultRectStyle = 0
    @AppStorage("mark.redactStyle") var defaultRedactStyle = 0
    @AppStorage("mark.spotShape") var defaultSpotShape = 0
    @AppStorage("mark.textSize") var defaultTextSize = 28.0
    @AppStorage("mark.stepSize") var defaultStepSize = 26.0
    @AppStorage("export.format") var exportFormat = 0
    var viewWidth: CGFloat = 1000 { didSet { if abs(viewWidth - oldValue) > 80 { restyle() } } }
    private var exportSession: AVAssetExportSession?
    lazy var captureSwatch: CGImage? = image.flatMap { MSBackgroundSwatch(3, 0, $0, 52) }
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
        let p = AVPlayer()  // VideoModel gives it the edited composition
        p.actionAtItemEnd = .pause
        player = p
        video = VideoModel(recording: recording, asset: asset, track: track, player: p, style: style)
    }

    var selected: Mark? { marks.first { $0.id == selectedID } }
    var selectedIndex: Int? { marks.firstIndex { $0.id == selectedID } }

    func bind<T>(_ kp: ReferenceWritableKeyPath<MSStyle, T>, _ name: String = "Change Look") -> Binding<T> {
        Binding(get: { self.style[keyPath: kp] }, set: { v in
            self.registerUndo(self.snapshot(), name, coalesce: "\(kp)")
            self.style[keyPath: kp] = v
            self.restyle()
        })
    }

    /// What the inspector shows settings for: the selected mark, else the current tool's.
    var inspectedKind: Mark.Kind? { selected?.kind ?? tool.kind }

    /// A property of the selected mark, or (nothing selected) what new marks get.
    func markBinding<T>(_ kp: WritableKeyPath<Mark, T>, _ def: ReferenceWritableKeyPath<EditorModel, T>,
                        _ name: String) -> Binding<T> {
        Binding(get: { self.selected?[keyPath: kp] ?? self[keyPath: def] },
                set: { v in
                    self[keyPath: def] = v
                    defer { self.ensureOverlays() }
                    guard let i = self.selectedIndex else { return }
                    self.registerUndo(self.snapshot(), name, coalesce: name + self.marks[i].id.uuidString)
                    self.marks[i][keyPath: kp] = v
                })
    }
    var colorBinding: Binding<Int> { markBinding(\.color, \.defaultColor, "Change Color") }
    var widthBinding: Binding<Double> { markBinding(\.width, \.defaultWidth, "Change Line Width") }
    func sizeBinding(_ kind: Mark.Kind) -> Binding<Double> {
        markBinding(\.size, kind == .step ? \.defaultStepSize : \.defaultTextSize, "Change Size")
    }
    func variantBinding(_ kind: Mark.Kind) -> Binding<Int> {
        let def: ReferenceWritableKeyPath<EditorModel, Int> =
            kind == .redact ? \.defaultRedactStyle : kind == .spotlight ? \.defaultSpotShape : \.defaultRectStyle
        return markBinding(\.variant, def, "Change Style")
    }

    /// A new mark of `kind` with the current defaults.
    func newMark(_ kind: Mark.Kind, at p: CGPoint) -> Mark {
        var mk = Mark(kind: kind, a: p, b: p, color: defaultColor, width: defaultWidth)
        switch kind {
        case .rect: mk.variant = defaultRectStyle
        case .redact: mk.variant = defaultRedactStyle
        case .spotlight: mk.variant = defaultSpotShape
        case .text: mk.size = defaultTextSize
        case .step: mk.size = defaultStepSize
        default: break
        }
        return mk
    }

    func setTool(_ t: Tool) {
        endEditing()
        tool = t
        if t != .select { selectedID = nil }
        ensureOverlays()
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        let kind = selected?.kind
        change("Delete \(kind?.title ?? "Mark")") { marks.removeAll { $0.id == id } }
        selectedID = nil
        editingID = nil
    }

    /// Arrow keys: move the selection by one point (ten with ⇧).
    func nudge(_ dx: Double, _ dy: Double) {
        guard let i = selectedIndex, let img = workImage else { return }
        let pts = CGSize(width: Double(img.width) / max(pixelScale, 1), height: Double(img.height) / max(pixelScale, 1))
        let ddx = dx / pts.width * crop.width, ddy = dy / pts.height * crop.height
        registerUndo(snapshot(), "Move", coalesce: "nudge" + marks[i].id.uuidString)
        marks[i].a.x += ddx; marks[i].b.x += ddx
        marks[i].a.y += ddy; marks[i].b.y += ddy
    }

    // ---- Text editing ----

    private var editBefore: Snapshot?

    func beginEditing(_ id: UUID, before: Snapshot? = nil) {
        endEditing()
        editBefore = before ?? snapshot()
        selectedID = id
        editingID = id
    }

    /// Finish typing: empty text goes away; the whole edit undoes as one step.
    func endEditing() {
        guard let id = editingID else { return }
        editingID = nil
        if let i = marks.firstIndex(where: { $0.id == id }),
           marks[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            marks.remove(at: i)
            selectedID = nil
        }
        if let before = editBefore, before.marks != marks { registerUndo(before, "Text") }
        editBefore = nil
    }

    // ---- Undo ----

    struct Snapshot {
        var marks: [Mark]
        var crop: CGRect
        var style: MSStyle
    }

    func snapshot() -> Snapshot { Snapshot(marks: marks, crop: crop, style: style.copy() as! MSStyle) }

    private var coalesceKey: String?
    private var coalesceTime = Date.distantPast

    /// Make the change since `before` undoable. Changes to the same `coalesce` key in quick succession
    /// (a slider drag, a run of nudges) undo as one.
    func registerUndo(_ before: Snapshot, _ name: String, coalesce: String? = nil) {
        let now = Date()
        defer { coalesceTime = now }
        if let coalesce, coalesce == coalesceKey, now.timeIntervalSince(coalesceTime) < 1.5 { return }
        coalesceKey = coalesce
        guard let um = window?.undoManager else { return }
        um.registerUndo(withTarget: self) { $0.restore(before, name) }
        um.setActionName(name)
    }

    /// Run `body` as one undoable step (if it changed marks or crop).
    func change(_ name: String, _ body: () -> Void) {
        let before = snapshot()
        body()
        if before.marks != marks || before.crop != crop { registerUndo(before, name) }
    }

    private func restore(_ s: Snapshot, _ name: String) {
        let current = snapshot()
        coalesceKey = nil
        editingID = nil
        editBefore = nil
        window?.undoManager?.registerUndo(withTarget: self) { $0.restore(current, name) }
        window?.undoManager?.setActionName(name)
        marks = s.marks
        crop = s.crop
        style = s.style.copy() as! MSStyle
        if let id = selectedID, !marks.contains(where: { $0.id == id }) { selectedID = nil }
        restyle()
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
        change(r == unitRect ? "Reset Crop" : "Crop") { crop = r.intersection(unitRect) }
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
        if let video {
            video.restyle()
            return
        }
        guard let image = workImage else { return }
        generation += 1
        let gen = generation, scale = pixelScale
        let style = self.style.copy() as! MSStyle
        // About the canvas's pixel size: enough to be sharp, small enough to be quick.
        let w = min(exportWidth, max(1200, Double(viewWidth) * 2))
        let modes = wantedModes
        requestedModes = modes
        DispatchQueue.global(qos: .userInteractive).async {
            var L = MSLayout()
            let img = MSRenderStillMarked(image, scale, style, w, nil, &L)
            // Redactions preview as these, clipped to each box; the export bakes them into the pixels.
            var overlays: [Int: CGImage] = [:]
            for mode in modes {
                let all = [0, 0, 1, 1, Double(mode)].withUnsafeBufferPointer { Data(buffer: $0) }
                overlays[mode] = MSRenderStillMarked(image, scale, style, w, all, nil)
            }
            DispatchQueue.main.async {
                guard gen == self.generation else { return }
                self.preview = img
                self.previewLayout = L
                self.redactOverlays = overlays
            }
        }
    }

    private var requestedModes = Set<Int>()
    /// Redaction styles the canvas may need to show: those in use, and the one the Redact tool would draw.
    private var wantedModes: Set<Int> {
        var s = Set(marks.filter { $0.kind == .redact }.map(\.variant))
        if tool == .redact { s.insert(defaultRedactStyle) }
        return s
    }
    func ensureOverlays() {
        if image != nil, !wantedModes.isSubset(of: requestedModes) { restyle() }
    }

    // ---- Copy / export ----

    /// The finished screenshot at full size: redactions destroyed in the pixels, marks drawn on top.
    func stillImage() -> CGImage? {
        guard let image = workImage else { return nil }
        var L = MSLayout()
        let redact = redactionData(marks, crop: crop)
        guard let base = MSRenderStillMarked(image, pixelScale, style, exportWidth, redact, &L) else { return nil }
        let rest = marks.filter { $0.kind != .redact && !($0.kind == .text && $0.text.isEmpty) }
        if rest.isEmpty { return base }
        let r = ImageRenderer(content: StillComposite(image: base, layout: L, marks: rest, crop: crop, style: style,
                                                      size: CGSize(width: L.out_w / 2, height: L.out_h / 2)))
        r.scale = 2
        return r.cgImage
    }

    func stillPNG() -> Data? { stillImage().map(MSPNGData) }

    /// Drag the finished image out of the editor into another app.
    func dragOut(from view: NSView, event: NSEvent, ended: (() -> Void)? = nil) {
        endEditing()
        ImageDrag.shared.begin(from: view, event: event, name: title, thumbnail: preview, png: { self.stillPNG() }, ended: ended)
    }

    func copy() {
        if let video { video.copy(); return }
        endEditing()
        guard let png = stillPNG() else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
    }

    func reveal() {
        if let url = recording?.movieURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func export() {
        if let video { video.export(.mp4); return }
        guard let window else { return }
        let panel = NSSavePanel()
        let f = StillFormat(rawValue: exportFormat) ?? .png
        panel.allowedContentTypes = [f.type]
        panel.nameFieldStringValue = title + "." + f.ext
        let q = NSPopUpButton()
        q.addItems(withTitles: StillFormat.allCases.map(\.title))
        q.selectItem(at: f.rawValue)
        formatTarget.changed = { [weak panel] i in
            guard let panel, let f = StillFormat(rawValue: i) else { return }
            panel.allowedContentTypes = [f.type]
            panel.nameFieldStringValue = (panel.nameFieldStringValue as NSString).deletingPathExtension + "." + f.ext
        }
        q.target = formatTarget
        q.action = #selector(PopUpTarget.changed(_:))
        let acc = NSStackView(views: [NSTextField(labelWithString: "Format:"), q])
        acc.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        panel.accessoryView = acc
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                let f = StillFormat(rawValue: q.indexOfSelectedItem) ?? .png
                self.exportFormat = f.rawValue
                do {
                    guard let img = self.stillImage(), let data = f.encode(img) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try data.write(to: url, options: .atomic)
                } catch { MSShowError("Couldn't save the image", error) }
            }
        }
    }

    func cancelExport() { exportSession?.cancelExport() }
    private let formatTarget = PopUpTarget()
}

/// Target-action for the save panel's format popup.
final class PopUpTarget: NSObject {
    var changed: ((Int) -> Void)?
    @objc func changed(_ sender: NSPopUpButton) { changed?(sender.indexOfSelectedItem) }
}

// ---- Canvas ----

struct CanvasView: View {
    @ObservedObject var m: EditorModel
    @FocusState private var focused: Bool
    @FocusState private var textFocused: Bool
    @State private var mode = 0          // 0 none, 1 create, 2 move, 3 handle, 4 crop, 5 ⌥ pressed, 6 dragging out
    @State private var handleIndex = 0
    @State private var startMark: Mark?
    @State private var draft: Mark?
    @State private var cropDraft = CGRect.zero
    @State private var pinchBase: CGFloat?
    @State private var before: EditorModel.Snapshot?
    @State private var lastClick: (id: UUID, time: Date)?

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
                        let d = drawing(ir)
                        var marks = ctx
                        marks.clip(to: Path(ir))
                        d.drawAll(draft.map { m.marks + [$0] } ?? m.marks, hiding: m.editingID, in: &marks)
                        if let s = m.selected, m.editingID != s.id || s.kind != .text { drawSelection(s, ir, &ctx) }
                        if mode == 4, cropDraft.width > 0 { drawCrop(cropDraft, ir, size, &ctx) }
                    }
                    .allowsHitTesting(false)
                    if let id = m.editingID, let mk = m.marks.first(where: { $0.id == id }) {
                        textEditor(mk, ir)
                    }
                }
                .frame(width: content.width, height: content.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if mode == 0 { down(v.startLocation, ir) }
                        dragged(v.location, v.startLocation, ir)
                    }
                    .onEnded { v in up(v.location, ir) })
                .onContinuousHover { phase in
                    if case .active(let p) = phase { cursor(at: p, ir).set() } else { NSCursor.arrow.set() }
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
        .onExitCommand { m.endEditing(); m.setTool(.select); m.selectedID = nil }
        .onKeyPress(characters: .letters) { press in
            guard m.editingID == nil, press.modifiers.isEmpty, let c = press.characters.lowercased().first,
                  let t = Tool.allCases.first(where: { $0.key == c }) else { return .ignored }
            m.setTool(t)
            return .handled
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard m.editingID == nil, m.selectedID != nil else { return .ignored }
            let step = press.modifiers.contains(.shift) ? 10.0 : 1.0
            switch press.key {
            case .leftArrow: m.nudge(-step, 0)
            case .rightArrow: m.nudge(step, 0)
            case .upArrow: m.nudge(0, -step)
            default: m.nudge(0, step)
            }
            return .handled
        }
    }

    // ---- Text ----

    /// Typing happens in a real text field laid exactly over where the text will be drawn.
    private func textEditor(_ mk: Mark, _ ir: CGRect) -> some View {
        let k = scale(ir), p = view(mk.a, ir)
        let halo = haloColor(mk.color)
        return TextField("Text", text: Binding(
            get: { m.marks.first { $0.id == mk.id }?.text ?? "" },
            set: { v in if let i = m.marks.firstIndex(where: { $0.id == mk.id }) { m.marks[i].text = v } }),
            axis: .vertical)
            .textFieldStyle(.plain)
            .font(Font(markFont(mk.size * k)))
            .foregroundStyle(markColors[max(0, min(markColors.count - 1, mk.color))].color)
            .shadow(color: halo, radius: 0.5)
            .shadow(color: halo, radius: max(1, mk.size * k * 0.06))
            .fixedSize()
            .focused($textFocused)
            .onSubmit {
                m.endEditing()
                if m.tool == .text { m.setTool(.select) }
            }
            .onExitCommand { m.endEditing() }
            .onAppear { textFocused = true }
            .onChange(of: textFocused) { _, f in if !f { m.endEditing() } }
            .offset(x: p.x, y: p.y)
            .id(mk.id)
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

    /// View points per export point.
    private func scale(_ ir: CGRect) -> CGFloat { ir.width / (m.exportWidth / 2) }

    private func drawing(_ ir: CGRect) -> MarkDrawing {
        MarkDrawing(map: { view($0, ir) }, k: scale(ir), content: contentPath(contentRect(ir), m.style),
                    base: m.preview.map { ($0, ir) }, redacted: m.redactOverlays)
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

    /// The screenshot's area on screen (inside any background padding and title bar).
    private func contentRect(_ ir: CGRect) -> CGRect {
        let a = view(m.crop.origin, ir), b = view(CGPoint(x: m.crop.maxX, y: m.crop.maxY), ir)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    private func viewRect(_ mk: Mark, _ ir: CGRect) -> CGRect {
        switch mk.kind {
        case .text:
            return CGRect(origin: view(mk.a, ir), size: textSize(mk, k: scale(ir)))
        case .step:
            let c = view(mk.a, ir), d = stepDiameter(mk, k: scale(ir))
            return CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        default:
            let a = view(mk.a, ir), b = view(mk.b, ir)
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        }
    }

    /// Boxes: the four corners. Arrow: tail and tip. Text and steps: one corner that scales them.
    private func handles(_ mk: Mark, _ ir: CGRect) -> [CGPoint] {
        let a = view(mk.a, ir), b = view(mk.b, ir)
        switch mk.kind {
        case .arrow: return [a, b]
        case .text:
            let r = viewRect(mk, ir)
            return [CGPoint(x: r.maxX + 3, y: r.maxY + 3)]
        case .step:
            let r = viewRect(mk, ir)
            return [CGPoint(x: r.midX + r.width * 0.3536, y: r.midY + r.height * 0.3536)]
        default:
            return [a, CGPoint(x: b.x, y: a.y), CGPoint(x: a.x, y: b.y), b]
        }
    }

    private func hit(_ mk: Mark, _ p: CGPoint, _ ir: CGRect) -> Bool {
        let tol = max(8, mk.width * scale(ir))
        switch mk.kind {
        case .arrow:
            let a = view(mk.a, ir), b = view(mk.b, ir)
            let dx = b.x - a.x, dy = b.y - a.y, l2 = max(dx * dx + dy * dy, 1)
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy)) <= tol
        case .step:
            let r = viewRect(mk, ir)
            return hypot(p.x - r.midX, p.y - r.midY) <= r.width / 2 + 4
        case .text:
            return viewRect(mk, ir).insetBy(dx: -6, dy: -4).contains(p)
        default:
            return viewRect(mk, ir).insetBy(dx: -tol, dy: -tol).contains(p)
        }
    }

    /// The mark under `p`, in the order they're drawn (top first).
    private func topMark(at p: CGPoint, _ ir: CGRect) -> Mark? {
        for layer in [2, 1, 0] {
            if let mk = m.marks.last(where: { $0.kind.layer == layer && hit($0, p, ir) }) { return mk }
        }
        return nil
    }

    private func handleIndex(at p: CGPoint, _ ir: CGRect) -> Int? {
        guard let s = m.selected else { return nil }
        return handles(s, ir).firstIndex { hypot(p.x - $0.x, p.y - $0.y) <= 9 }
    }

    private func cursor(at p: CGPoint, _ ir: CGRect) -> NSCursor {
        if NSEvent.modifierFlags.contains(.option) { return .openHand }
        switch m.tool {
        case .select:
            if mode == 2 { return .closedHand }
            if handleIndex(at: p, ir) != nil { return .crosshair }
            if let mk = topMark(at: p, ir) { return mk.kind == .text && mk.id == m.editingID ? .iBeam : .openHand }
            return .arrow
        case .text:
            return contentRect(ir).contains(p) ? .iBeam : .arrow
        default:
            return contentRect(ir).contains(p) ? .crosshair : .arrow
        }
    }

    private func drawSelection(_ s: Mark, _ ir: CGRect, _ ctx: inout GraphicsContext) {
        if s.kind != .arrow {
            let r = viewRect(s, ir).insetBy(dx: s.kind == .text ? -3 : 0, dy: s.kind == .text ? -3 : 0)
            let shape = s.kind == .step ? Path(ellipseIn: r.insetBy(dx: -3, dy: -3)) : Path(r)
            ctx.stroke(shape, with: .color(.accentColor.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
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
        before = m.snapshot()
        if NSEvent.modifierFlags.contains(.option) {  // ⌥-drag: take the image to another app
            mode = 5
            return
        }
        if m.editingID != nil {
            // A click outside the text being typed finishes it.
            let editing = m.marks.first { $0.id == m.editingID }
            if let e = editing, hit(e, p, ir) { mode = -1; return }
            focused = true
            m.endEditing()
            if m.tool == .text { m.setTool(.select) }
            mode = -1
            return
        }
        focused = true
        let inside = contentRect(ir).contains(p)
        switch m.tool {
        case .crop:
            mode = inside ? 4 : -1
            cropDraft = .zero
            return
        case .text:
            guard inside else { mode = -1; return }
            if let t = topMark(at: p, ir), t.kind == .text {
                m.beginEditing(t.id)
            } else {
                // Click lands on the middle of the first line.
                let k = scale(ir)
                let lineH = markFont(m.defaultTextSize * k).boundingRectForFont.height
                var mk = m.newMark(.text, at: norm(CGPoint(x: p.x - 2, y: p.y - lineH * 0.45), ir))
                mk.b = mk.a
                let snap = m.snapshot()
                m.marks.append(mk)
                m.beginEditing(mk.id, before: snap)
            }
            mode = -1
            return
        case .select:
            break
        default:
            guard inside, let kind = m.tool.kind else { mode = -1; return }
            draft = m.newMark(kind, at: norm(p, ir))
            mode = 1
            return
        }
        if let i = handleIndex(at: p, ir), let s = m.selected {
            mode = 3; handleIndex = i; startMark = s
            return
        }
        if let hitMark = topMark(at: p, ir) {
            if hitMark.kind == .text, let l = lastClick, l.id == hitMark.id, Date().timeIntervalSince(l.time) < 0.45 {
                m.beginEditing(hitMark.id)  // double-click edits
                lastClick = nil
                mode = -1
                return
            }
            lastClick = (hitMark.id, Date())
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
            if draft?.kind == .step { draft?.a = n; draft?.b = n } else { draft?.b = n }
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
            switch s.kind {
            case .arrow:
                if handleIndex == 0 { m.marks[i].a = n } else { m.marks[i].b = n }
            case .text, .step:
                // Scale with the distance from the anchor.
                let anchor = s.kind == .text ? view(s.a, ir) : viewRect(s, ir).center
                let h0 = handles(s, ir)[0]
                let d0 = max(hypot(h0.x - anchor.x, h0.y - anchor.y), 1), d1 = hypot(p.x - anchor.x, p.y - anchor.y)
                m.marks[i].size = s.kind == .text ? min(max(s.size * d1 / d0, 12), 120) : min(max(s.size * d1 / d0, 14), 72)
            default:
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
        case 5:
            guard hypot(p.x - start.x, p.y - start.y) > 4, let v = m.window?.contentView, let e = NSApp.currentEvent else { return }
            mode = 6
            m.dragOut(from: v, event: e) { mode = 0 }
        default:
            break
        }
    }

    private func up(_ p: CGPoint, _ ir: CGRect) {
        if mode == 6 { return }  // the drag session ends it
        if mode == 1, var d = draft {
            let a = view(d.a, ir), b = view(d.b, ir)
            if d.kind != .step, hypot(b.x - a.x, b.y - a.y) < 6 {
                // A click without a drag: a sensibly sized mark where you clicked.
                let k = scale(ir)
                switch d.kind {
                case .arrow:
                    d.a = norm(CGPoint(x: a.x - 110 * k, y: a.y + 80 * k), ir)
                    d.b = norm(a, ir)
                default:
                    let w = (d.kind == .redact ? 140 : 180) * k, h = (d.kind == .redact ? 36 : 110) * k
                    d.a = norm(CGPoint(x: a.x - w / 2, y: a.y - h / 2), ir)
                    d.b = norm(CGPoint(x: a.x + w / 2, y: a.y + h / 2), ir)
                }
            }
            m.marks.append(d)
            if let before { m.registerUndo(before, "Add \(d.kind.title)") }
            if d.kind == .step {
                m.selectedID = nil  // keep dropping numbers
            } else {
                m.setTool(.select)
                m.selectedID = d.id
            }
        }
        if (mode == 2 || mode == 3), let before, before.marks != m.marks {
            m.registerUndo(before, mode == 2 ? "Move" : "Resize")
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
        before = nil
        cropDraft = .zero
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

// ---- Inspector ----

struct Inspector: View {
    @ObservedObject var m: EditorModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: m.bind(\.backgroundEnabled).animation()) {
                    Text("Background")
                    Text("Backdrop, padding and shadow")
                }
                if m.style.backgroundEnabled {
                    Swatches(m: m)
                    if !m.isVideo {
                        Toggle(isOn: m.bind(\.windowFrame)) {
                            Text("Window frame")
                            Text("A title bar with traffic lights")
                        }
                    }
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
                if let video = m.video { VideoInspector(v: video) }
                Section("Cursor") {
                    Toggle("Show cursor", isOn: m.bind(\.showCursor))
                    Toggle("Smooth movement", isOn: m.bind(\.smoothCursor))
                    Toggle("Hide when idle", isOn: m.bind(\.hideIdleCursor))
                    Toggle("Click ripple", isOn: m.bind(\.ripple))
                    Slider(value: m.bind(\.cursorScale), in: 0.6...3) { Text("Size") }
                }
                VideoEffectsSections(m: m)
            } else {
                MarkSection(m: m)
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

/// Settings for the selected mark, or for what the current tool draws.
struct MarkSection: View {
    @ObservedObject var m: EditorModel

    var body: some View {
        let kind = m.inspectedKind
        Section {
            if kind != .redact && kind != .spotlight {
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
            }
            switch kind {
            case .rect:
                Picker("Style", selection: m.variantBinding(.rect)) {
                    Text("Outline").tag(0)
                    Text("Filled").tag(1)
                    Text("Highlight").tag(2)
                }
                .pickerStyle(.segmented)
                if m.variantBinding(.rect).wrappedValue != 2 {
                    Slider(value: m.widthBinding, in: 2...14) { Text("Line width") }
                }
            case .text:
                Slider(value: m.sizeBinding(.text), in: 12...120) { Text("Size") }
            case .step:
                Slider(value: m.sizeBinding(.step), in: 14...72) { Text("Size") }
            case .redact:
                Picker("Style", selection: m.variantBinding(.redact)) {
                    Text("Pixelate").tag(0)
                    Text("Blur").tag(1)
                }
                .pickerStyle(.segmented)
            case .spotlight:
                Picker("Shape", selection: m.variantBinding(.spotlight)) {
                    Text("Rectangle").tag(0)
                    Text("Ellipse").tag(1)
                }
                .pickerStyle(.segmented)
            default:
                Slider(value: m.widthBinding, in: 2...14) { Text("Line width") }
            }
        } header: {
            Text(kind?.title ?? "Annotations")
        } footer: {
            Text(footer(kind))
        }
    }

    private func footer(_ kind: Mark.Kind?) -> String {
        if let s = m.selected {
            return s.kind == .text ? "Double-click to edit. Drag to move, the handle to resize; ⌫ deletes."
                                   : "Drag to move, the handles to resize; arrow keys nudge, ⌫ deletes."
        }
        switch kind {
        case .text: return "Click where the text goes and type. Return finishes."
        case .step: return "Click to drop 1, 2, 3… in order. Deleting one renumbers the rest."
        case .redact: return "Drag over anything private. The pixels are destroyed in the export, not just covered."
        case .spotlight: return "Drag around what matters; everything else dims."
        case nil: return "Rectangle (R), Circle (O), Arrow (A), Text (T), Steps (N), Redact (B) and Spotlight (S) are in the toolbar. Select a mark to change it; ⌫ deletes."
        default: return "Drag over the image, or click for a default size."
        }
    }
}

/// Backdrops: gradient presets, then the desktop picture, the blurred capture, and a solid color.
struct Swatches: View {
    @ObservedObject var m: EditorModel
    @MainActor static var cache: [String: CGImage] = [:]

    var body: some View {
        let n = MSBackgroundCount()
        VStack(spacing: 8) {
            ForEach(0..<(n + 5) / 6, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row * 6..<min(n, row * 6 + 6), id: \.self) { i in
                        swatch(kind: 0, preset: i, help: MSBackgroundName(i)) { image(0, i) }
                    }
                }
            }
            HStack(spacing: 8) {
                swatch(kind: 2, preset: 0, help: "Desktop picture") { image(2, 0) }
                if m.image != nil {
                    swatch(kind: 3, preset: 0, help: "Blurred screenshot") { image(3, 0) }
                }
                swatch(kind: 1, preset: 0, help: "Solid color") {
                    // A color wheel rim says "any color".
                    Circle().fill(Color(rgb: m.style.backgroundRGB))
                        .padding(3.5)
                        .background(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                }
            }
            if m.style.backgroundKind == 1 {
                ColorPicker("Color", selection: Binding(
                    get: { Color(rgb: self.m.style.backgroundRGB) },
                    set: { c in self.m.bind(\.backgroundRGB, "Change Color").wrappedValue = c.rgb }),
                    supportsOpacity: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 2)
    }

    private func selected(_ kind: Int, _ preset: Int) -> Bool {
        m.style.backgroundKind == kind && (kind != 0 || m.style.background == preset)
    }

    private func swatch<S: View>(kind: Int, preset: Int, help: String, @ViewBuilder fill: () -> S) -> some View {
        Button {
            m.registerUndo(m.snapshot(), "Change Background")
            if kind == 2 { MSRefreshWallpaper() }
            m.style.backgroundKind = kind
            if kind == 0 { m.style.background = preset }
            m.restyle()
        } label: {
            fill()
                .frame(width: 22, height: 22)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
                .padding(2)
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: selected(kind, preset) ? 2 : 0))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder private func image(_ kind: Int, _ preset: Int) -> some View {
        let key = "\(kind)-\(preset)"
        let img: CGImage? = kind == 3 ? m.captureSwatch : Self.cache[key] ?? {
            let i = MSBackgroundSwatch(kind, preset, nil, 52)
            if kind == 2 && !MSHasWallpaper() { return i }  // don't cache the fallback
            Self.cache[key] = i
            return i
        }()
        if let img { Image(decorative: img, scale: 2).resizable() } else { Color.gray }
    }
}

extension Color {
    init(rgb: Int) {
        self.init(.sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    var rgb: Int {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return 0 }
        func b(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return b(c.redComponent) << 16 | b(c.greenComponent) << 8 | b(c.blueComponent)
    }
}

// ---- Window content ----

struct EditorView: View {
    @ObservedObject var m: EditorModel
    @State private var inspector = true

    var body: some View {
        Group {
            if let video = m.video {
                VideoEditorView(v: video)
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
                                .help(t.help)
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
                if let video = m.video {
                    VideoToolbarItems(v: video)
                } else {
                    DragOutHandle(name: { m.title }, thumbnail: { m.preview }, png: { m.endEditing(); return m.stillPNG() })
                        .frame(width: 32, height: 28)
                        .help("Drag the image into another app (or ⌥-drag the canvas)")
                    Button { m.copy() } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .keyboardShortcut(m.editingID == nil ? KeyboardShortcut("c") : nil)  // ⌘C copies text while typing
                        .help("Copy the image (⌘C)")
                    Button { m.export() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                        .help("Export as PNG, JPEG or HEIC")
                }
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

/// Answers the Edit menu's Copy (⌘C), Undo and Redo when nothing inside the window claims them.
final class EditorNSWindow: NSWindow {
    var onCopy: (() -> Void)?
    weak var model: EditorModel?  // for agents finding the open editors (Agent.swift)
    @objc func copy(_ sender: Any?) { onCopy?() }
    @objc func undo(_ sender: Any?) { undoManager?.undo() }
    @objc func redo(_ sender: Any?) { undoManager?.redo() }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return onCopy != nil
        case #selector(undo(_:)):
            item.title = undoManager?.undoMenuItemTitle ?? "Undo"
            return undoManager?.canUndo ?? false
        case #selector(redo(_:)):
            item.title = undoManager?.redoMenuItemTitle ?? "Redo"
            return undoManager?.canRedo ?? false
        default: return super.validateMenuItem(item)
        }
    }
}

@MainActor
enum EditorWindow {
    static func open(_ m: EditorModel) {
        let host = NSHostingController(rootView: EditorView(m: m))
        host.sceneBridgingOptions = [.toolbars, .title]
        let w = EditorNSWindow(contentViewController: host)
        w.onCopy = { [weak m] in m?.copy() }
        w.model = m
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.setContentSize(NSSize(width: 1180, height: 760))
        w.center()
        w.title = m.title
        m.window = w
        if !m.isVideo { MSRefreshWallpaper() }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { m.player?.pause(); m.video?.saveNow() }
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
        MSRefreshWallpaper()
        SettingsWindow.show()
        let out = URL(fileURLWithPath: dir as String)
        @MainActor func pump(_ s: Double) { RunLoop.current.run(until: Date(timeIntervalSinceNow: s)) }
        @MainActor func save(_ m: EditorModel, _ name: String, _ f: StillFormat = .png) {
            guard let img = m.stillImage(), let data = f.encode(img) else { print("selftest: \(name) failed"); return }
            try? data.write(to: out.appendingPathComponent(name))
            print("selftest: \(name) \(img.width)x\(img.height), \(data.count / 1024) KB")
        }
        func mark(_ k: Mark.Kind, _ a: (Double, Double), _ b: (Double, Double)? = nil, color: Int = 0, variant: Int = 0,
                  text: String = "", size: Double = 28) -> Mark {
            let pa = CGPoint(x: a.0, y: a.1)
            return Mark(kind: k, a: pa, b: b.map { CGPoint(x: $0.0, y: $0.1) } ?? pa, color: color, width: 5,
                        variant: variant, text: text, size: size)
        }

        // Every tool, on a mesh gradient with the window frame.
        let m = EditorModel(image: shot, pixelScale: 1)
        m.marks = [
            mark(.redact, (0.245, 0.105), (0.405, 0.25)),
            mark(.redact, (0.435, 0.105), (0.595, 0.25), variant: 1),
            mark(.spotlight, (0.62, 0.36), (0.99, 0.66)),
            mark(.circle, (0.24, 0.40), (0.50, 0.66)),
            mark(.arrow, (0.80, 0.86), (0.60, 0.70), color: 4),
            mark(.rect, (0.64, 0.40), (0.79, 0.64), color: 3),
            mark(.rect, (0.83, 0.73), (0.97, 0.80), color: 2, variant: 2),
            mark(.rect, (0.24, 0.70), (0.40, 0.92), color: 5, variant: 1),
            mark(.text, (0.43, 0.72), color: 0, text: "Shipped in 2.4!", size: 30),
            mark(.text, (0.62, 0.30), color: 6, text: "White on black halo", size: 22),
            mark(.step, (0.26, 0.38), size: 26),
            mark(.step, (0.66, 0.38), size: 26),
            mark(.step, (0.86, 0.38), color: 4, size: 26),
        ]
        m.style.backgroundEnabled = true
        m.style.backgroundKind = 0
        m.style.background = 6  // Aurora
        m.style.windowFrame = true
        m.selectedID = m.marks[8].id
        EditorWindow.open(m)
        pump(1.5)
        save(m, "marked.png")
        save(m, "marked.jpg", .jpeg)
        save(m, "marked.heic", .heic)

        // Undo and redo through the window's undo manager.
        let count = m.marks.count
        m.selectedID = m.marks[10].id
        m.deleteSelected()  // the first step: the others renumber to 1, 2
        save(m, "steps-renumbered.png")
        m.window?.undoManager?.undo()
        let undone = m.marks.count
        m.window?.undoManager?.redo()
        print("selftest: undo \(count) -> \(m.marks.count) marks after redo, \(undone) after undo")
        m.window?.undoManager?.undo()

        // More backdrops.
        for (name, kind, preset) in [("bg-blurred.png", 3, 0), ("bg-wallpaper.png", 2, 0), ("bg-bloom.png", 0, 7),
                                     ("bg-midnight.png", 0, 10), ("bg-solid.png", 1, 0)] {
            m.style.backgroundKind = kind
            m.style.background = preset
            m.style.windowFrame = kind != 3
            save(m, name)
        }
        m.style.backgroundKind = 0
        m.style.background = 6
        m.style.windowFrame = true
        m.selectedID = m.marks[8].id
        m.restyle()
        pump(1.0)

        var done = false
        Task { @MainActor in
            var n = 0
            for w in app.windows where w.isVisible {
                if let img = await captureWindow(w) {
                    try? MSPNGData(img).write(to: out.appendingPathComponent("window-\(n)-\(w.title.prefix(10).replacingOccurrences(of: " ", with: "_")).png"))
                }
                n += 1
            }
            // The editor again, typing into a text mark with the Text tool's inspector.
            m.setTool(.text)
            var t = m.newMark(.text, at: CGPoint(x: 0.3, y: 0.08))
            t.text = "Typing…"
            m.marks.append(t)
            m.beginEditing(t.id)
            try? await Task.sleep(for: .seconds(0.8))
            if let img = await captureWindow(m.window!) {
                try? MSPNGData(img).write(to: out.appendingPathComponent("window-editor-typing.png"))
            }
            m.endEditing()

            done = true
        }
        while !done { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        for w in app.windows { w.close() }
    }
}
