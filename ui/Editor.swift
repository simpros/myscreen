// The editor: canvas, tools in the window toolbar, a grouped inspector, export.
// Glass effects are real Liquid Glass (SwiftUI .glassEffect) laid over the rendered image; exports
// capture that same view, so what you see is exactly what you get.
import AppKit
import AVKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum Tool: Int, CaseIterable, Identifiable {
    case select, glass, frost, spotlight, highlight
    var id: Self { self }
    var kind: MSAnnotationKind? {
        switch self {
        case .select: nil
        case .glass: .annotateGlass
        case .frost: .annotateFrost
        case .spotlight: .annotateSpotlight
        case .highlight: .annotateHighlight
        }
    }
    var title: String {
        switch self {
        case .select: "Select"
        case .glass: "Glass"
        case .frost: "Frost"
        case .spotlight: "Spotlight"
        case .highlight: "Highlight"
        }
    }
    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .glass: "circle.circle"
        case .frost: "square.on.square.squareshape.controlhandles"
        case .spotlight: "light.max"
        case .highlight: "highlighter"
        }
    }
    var key: Character {
        switch self {
        case .select: "v"
        case .glass: "g"
        case .frost: "f"
        case .spotlight: "s"
        case .highlight: "h"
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
    @Published var annotations: [MSAnnotation] = []
    @Published var selected: MSAnnotation?
    @Published var tool: Tool = .select
    @Published var revision = 0          // bumped when a style or effect property (a class field) changes
    @Published var preview: CGImage?
    @Published var previewLayout = MSLayout()
    @Published var exportProgress: Double?
    private var template: MSAnnotation?
    private var exportSession: AVAssetExportSession?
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

    // ---- Bindings for the inspector ----

    func bind<T>(_ kp: ReferenceWritableKeyPath<MSStyle, T>) -> Binding<T> {
        Binding(get: { self.style[keyPath: kp] }, set: { self.style[keyPath: kp] = $0; self.changed() })
    }

    /// What the effect inspector edits: the selected effect, or the look of new ones for the active tool.
    var effectTarget: MSAnnotation? {
        if let selected { return selected }
        guard let kind = tool.kind else { return nil }
        if template?.kind != kind { template = MSAnnotation(kind, rect: .zero) }
        return template
    }

    func param(_ key: String) -> Binding<Double> {
        Binding(get: { (self.effectTarget?.value(forKey: key) as? NSNumber)?.doubleValue ?? 0 },
                set: { v in
                    guard let t = self.effectTarget else { return }
                    t.setValue(v, forKey: key)
                    t.saveAsKindDefault()
                    self.changed()
                })
    }

    func intParam(_ key: String) -> Binding<Int> {
        Binding(get: { (self.effectTarget?.value(forKey: key) as? NSNumber)?.intValue ?? 0 },
                set: { v in
                    guard let t = self.effectTarget else { return }
                    t.setValue(v, forKey: key)
                    t.saveAsKindDefault()
                    self.changed()
                })
    }

    func resetEffect() {
        guard let t = effectTarget else { return }
        UserDefaults.standard.removeObject(forKey: "effect.\(t.kind.rawValue)")
        let fresh = MSAnnotation(t.kind, rect: t.rect)
        if t === selected, let i = annotations.firstIndex(where: { $0 === t }) {
            annotations[i] = fresh
            selected = fresh
        } else {
            template = fresh
        }
        changed()
    }

    func setTool(_ t: Tool) {
        tool = t
        if t != .select { selected = nil }
        revision += 1
    }

    func deleteSelected() {
        guard let s = selected else { return }
        annotations.removeAll { $0 === s }
        selected = nil
        changed()
    }

    func removeAll() {
        annotations.removeAll()
        selected = nil
        changed()
    }

    /// Something changed: refresh the inspector and re-render, coalesced to one render per runloop turn.
    func changed() {
        revision += 1
        if pending { return }
        pending = true
        DispatchQueue.main.async {
            self.pending = false
            self.render()
        }
    }

    // ---- Rendering ----

    var exportWidth: Double { image.map { MSStillExportWidth($0, pixelScale, style) } ?? 1920 }

    func render() {
        if let player, let asset, let track, let recording {
            player.currentItem?.videoComposition = MSMakeComposition(asset, track, recording, style, 1920)
            if player.rate == 0 { player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) }
            return
        }
        guard let image else { return }
        var L = MSLayout()
        preview = MSRenderStill(image, pixelScale, annotations, style, min(exportWidth, 2400), true, &L)
        previewLayout = L
    }

    var glass: [GlassSpec] {
        annotations.filter { $0.kind == .annotateGlass }.map(GlassSpec.init)
    }

    // ---- Copy / export ----

    /// The full-size PNG, Liquid Glass included.
    func stillPNG() async -> Data? {
        guard let image else { return nil }
        var L = MSLayout()
        let hasGlass = annotations.contains { $0.kind == .annotateGlass }
        guard let base = MSRenderStill(image, pixelScale, annotations, style, exportWidth, hasGlass, &L) else { return nil }
        if hasGlass {
            if let baked = await GlassBaker.bake(base: base, layout: L, glass: glass) { return MSPNGData(baked) }
            // Couldn't capture the real glass (no Screen Recording permission?): fall back to the drawn approximation.
            guard let drawn = MSRenderStill(image, pixelScale, annotations, style, exportWidth, false, nil) else { return nil }
            return MSPNGData(drawn)
        }
        return MSPNGData(base)
    }

    func copy() {
        Task {
            guard let png = await stillPNG() else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(png, forType: .png)
        }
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
                    Task {
                        do { try await self.stillPNG()?.write(to: url, options: .atomic) }
                        catch { MSShowError("Couldn't save the image", error) }
                    }
                }
            }
        }
    }

    private func exportMovie(to url: URL, width: Double) {
        guard let recording, let asset, let track else { return }
        exportProgress = 0
        let ex = MSExportMovie(recording, asset, track, style, width, url) { error, cancelled in
            MainActor.assumeIsolated {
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

struct GlassSpec: Identifiable {
    let id: ObjectIdentifier
    let rect: CGRect      // normalized to the screenshot, top-left origin
    let radius: Double    // 0 square .. 1 pill
    let regular: Bool

    init(_ a: MSAnnotation) {
        id = ObjectIdentifier(a)
        rect = a.rect
        radius = a.radius
        regular = a.variant == 1
    }
}

// ---- The composed still: rendered image + real Liquid Glass ----

/// Laid out in "export points" (export pixels / 2), so preview and export match exactly.
struct StillComposite: View {
    let image: CGImage
    let layout: MSLayout
    let glass: [GlassSpec]
    let size: CGSize      // export points

    var body: some View {
        let k = size.width / layout.out_w  // points per layout pixel
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
            ForEach(glass) { g in
                let r = CGRect(x: (layout.x + g.rect.minX * layout.w) * k, y: (layout.y + g.rect.minY * layout.h) * k,
                               width: g.rect.width * layout.w * k, height: g.rect.height * layout.h * k)
                Color.clear
                    .frame(width: r.width, height: r.height)
                    .glassEffect(g.regular ? .regular : .clear,
                                 in: RoundedRectangle(cornerRadius: g.radius * min(r.width, r.height) / 2, style: .continuous))
                    .offset(x: r.minX, y: r.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// Renders StillComposite in a real window and captures it with ScreenCaptureKit, because Liquid Glass
/// is drawn by the window server and can't be rendered offscreen.
@MainActor
enum GlassBaker {
    static func bake(base: CGImage, layout: MSLayout, glass: [GlassSpec]) async -> CGImage? {
        guard let screen = NSScreen.main else { return nil }
        let scale = screen.backingScaleFactor
        let size = CGSize(width: layout.out_w / scale, height: layout.out_h / scale)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.sharingType = .readOnly
        w.contentView = NSHostingView(rootView: StillComposite(image: base, layout: layout, glass: glass, size: size))
        w.setFrame(NSRect(origin: screen.frame.origin, size: size), display: true)
        w.orderBack(nil)  // behind everything; ScreenCaptureKit captures it even when covered
        defer { w.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(400))
        return await capture(w, width: Int(layout.out_w), height: Int(layout.out_h))
    }

    /// One of our own windows, as the window server draws it (Liquid Glass included).
    static func capture(_ w: NSWindow, width: Int? = nil, height: Int? = nil) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let win = content.windows.first(where: { $0.windowID == CGWindowID(w.windowNumber) }) else { return nil }
            let cfg = SCStreamConfiguration()
            let scale = w.backingScaleFactor
            cfg.width = width ?? Int(w.frame.width * scale)
            cfg.height = height ?? Int(w.frame.height * scale)
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true
            cfg.captureResolution = .best
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: win),
                                                             configuration: cfg)
        } catch {
            return nil
        }
    }
}

// ---- Canvas ----

struct Canvas: View {
    @ObservedObject var m: EditorModel
    @FocusState private var focused: Bool
    @State private var mode = 0          // 0 none, 1 create, 2 move, 3 resize
    @State private var origin = CGPoint.zero
    @State private var start = CGRect.zero
    @State private var corner = 0
    @State private var draft = CGRect.zero

    var body: some View {
        GeometryReader { geo in
            let ir = imageRect(geo.size)
            ZStack(alignment: .topLeading) {
                if let img = m.preview, ir.width > 0 {
                    let plain = !m.style.backgroundEnabled
                    let exportPts = CGSize(width: m.exportWidth / 2, height: m.exportWidth / 2 * m.previewLayout.out_h / m.previewLayout.out_w)
                    StillComposite(image: img, layout: m.previewLayout, glass: m.glass, size: exportPts)
                        .scaleEffect(ir.width / exportPts.width, anchor: .topLeading)
                        .frame(width: ir.width, height: ir.height, alignment: .topLeading)
                        .clipShape(RoundedRectangle(cornerRadius: plain ? 6 : 2, style: .continuous))
                        .shadow(color: .black.opacity(plain ? 0.25 : 0.15), radius: plain ? 18 : 10, y: 6)
                        .offset(x: ir.minX, y: ir.minY)
                        .id(m.revision)
                }
                if mode == 1, draft.width > 0 {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .frame(width: draft.width, height: draft.height)
                        .offset(x: draft.minX, y: draft.minY)
                }
                if let s = m.selected {
                    let r = viewRect(s.rect, ir)
                    Rectangle()
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                        .frame(width: r.width + 3, height: r.height + 3)
                        .offset(x: r.minX - 1.5, y: r.minY - 1.5)
                    ForEach(0..<4, id: \.self) { i in
                        let c = handle(i, r)
                        Circle()
                            .fill(.white)
                            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.5))
                            .frame(width: 10, height: 10)
                            .offset(x: c.x - 5, y: c.y - 5)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if mode == 0 && v.translation == .zero || origin != v.startLocation { down(v.startLocation, ir) }
                    dragged(v.location, ir)
                }
                .onEnded { _ in up(ir) })
            .onContinuousHover { phase in
                if case .active = phase, m.tool != .select { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onDeleteCommand { m.deleteSelected() }
        .onExitCommand { m.setTool(.select); m.selected = nil; m.changed() }
        .onKeyPress(characters: .letters) { press in
            guard press.modifiers.isEmpty, let c = press.characters.lowercased().first,
                  let t = Tool.allCases.first(where: { $0.key == c }) else { return .ignored }
            m.setTool(t)
            return .handled
        }
    }

    private func imageRect(_ bounds: CGSize) -> CGRect {
        let L = m.previewLayout
        guard L.out_w > 0 else { return .zero }
        let area = CGRect(x: 32, y: 28, width: bounds.width - 64, height: bounds.height - 56)
        let f = min(area.width / L.out_w, area.height / L.out_h)
        guard f > 0 else { return .zero }
        let w = (L.out_w * f).rounded(), h = (L.out_h * f).rounded()
        return CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h)
    }

    private func viewRect(_ n: CGRect, _ ir: CGRect) -> CGRect {
        let L = m.previewLayout, f = ir.width / L.out_w
        return CGRect(x: ir.minX + (L.x + n.minX * L.w) * f, y: ir.minY + (L.y + n.minY * L.h) * f,
                      width: n.width * L.w * f, height: n.height * L.h * f)
    }

    private func norm(_ p: CGPoint, _ ir: CGRect) -> CGPoint {
        let L = m.previewLayout, f = ir.width / L.out_w
        return CGPoint(x: ((p.x - ir.minX) / f - L.x) / L.w, y: ((p.y - ir.minY) / f - L.y) / L.h)
    }

    private func normRect(_ v: CGRect, _ ir: CGRect) -> CGRect {
        let a = norm(v.origin, ir), b = norm(CGPoint(x: v.maxX, y: v.maxY), ir)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private func handle(_ i: Int, _ r: CGRect) -> CGPoint {
        CGPoint(x: i % 2 == 1 ? r.maxX : r.minX, y: i / 2 == 1 ? r.maxY : r.minY)
    }

    private func down(_ p: CGPoint, _ ir: CGRect) {
        focused = true
        origin = p
        if m.tool != .select {
            mode = ir.contains(p) ? 1 : -1
            draft = .zero
            return
        }
        if let s = m.selected {
            let r = viewRect(s.rect, ir)
            for i in 0..<4 {
                let c = handle(i, r)
                if abs(p.x - c.x) <= 9 && abs(p.y - c.y) <= 9 {
                    mode = 3; corner = i; start = s.rect
                    return
                }
            }
        }
        for a in m.annotations.reversed() where viewRect(a.rect, ir).insetBy(dx: -3, dy: -3).contains(p) {
            m.selected = a
            mode = 2
            start = a.rect
            m.revision += 1
            return
        }
        m.selected = nil
        mode = -1
        m.revision += 1
    }

    private func dragged(_ q: CGPoint, _ ir: CGRect) {
        let p = CGPoint(x: min(max(q.x, ir.minX), ir.maxX), y: min(max(q.y, ir.minY), ir.maxY))
        switch mode {
        case 1:
            draft = CGRect(x: min(origin.x, p.x), y: min(origin.y, p.y), width: abs(p.x - origin.x), height: abs(p.y - origin.y))
        case 2:
            guard let s = m.selected else { return }
            let a = norm(origin, ir), b = norm(p, ir)
            var r = start
            r.origin.x = min(max(r.minX + b.x - a.x, 0), 1 - r.width)
            r.origin.y = min(max(r.minY + b.y - a.y, 0), 1 - r.height)
            s.rect = r
            m.changed()
        case 3:
            guard let s = m.selected else { return }
            let fixed = CGPoint(x: corner % 2 == 1 ? start.minX : start.maxX, y: corner / 2 == 1 ? start.minY : start.maxY)
            let n = norm(p, ir)
            let r = CGRect(x: min(fixed.x, n.x), y: min(fixed.y, n.y), width: abs(n.x - fixed.x), height: abs(n.y - fixed.y))
            if r.width > 0.01 && r.height > 0.01 {
                s.rect = r.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                m.changed()
            }
        default:
            break
        }
    }

    private func up(_ ir: CGRect) {
        if mode == 1, draft.width > 8, draft.height > 8, let kind = m.tool.kind {
            let a = MSAnnotation(kind, rect: normRect(draft, ir))
            if let t = m.effectTarget, t.kind == kind {  // the look set up in the inspector
                for k in ["liquid", "blur", "radius", "tint", "rim", "shadow", "dim", "feather", "color", "variant"] {
                    a.setValue(t.value(forKey: k), forKey: k)
                }
            }
            m.annotations.append(a)
            m.setTool(.select)
            m.selected = a
            m.changed()
        }
        mode = 0
        origin = CGPoint(x: -1, y: -1)
        draft = .zero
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
                    Toggle("Click ripple", isOn: m.bind(\.ripple))
                    Slider(value: m.bind(\.cursorScale), in: 0.6...3) { Text("Size") }
                }
            } else {
                EffectSection(m: m)
            }
            Section {
                LabeledContent("Use this look for new captures") {
                    Button("Save as Default") { m.style.saveAsDefault() }
                }
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .id(m.revision)
    }
}

struct Swatches: View {
    @ObservedObject var m: EditorModel
    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<MSBackgroundCount(), id: \.self) { i in
                let c = colors(i)
                Button { m.style.background = i; m.changed() } label: {
                    Circle()
                        .fill(LinearGradient(colors: c, startPoint: .topLeading, endPoint: .bottomTrailing))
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

struct EffectSection: View {
    @ObservedObject var m: EditorModel

    private func params(_ kind: MSAnnotationKind) -> [(key: String, label: String, min: Double, max: Double)] {
        MSAnnotationParamList(kind).map { d in
            (d["key"] as? String ?? "", d["label"] as? String ?? "", (d["min"] as? NSNumber)?.doubleValue ?? 0,
             (d["max"] as? NSNumber)?.doubleValue ?? 1)
        }
    }

    var body: some View {
        if let t = m.effectTarget {
            Section {
                if t.kind == .annotateGlass {
                    Picker("Glass", selection: m.intParam("variant")) {
                        Text("Clear").tag(0)
                        Text("Regular").tag(1)
                    }
                    .pickerStyle(.segmented)
                }
                if t.kind == .annotateHighlight {
                    Picker("Color", selection: m.intParam("color")) {
                        ForEach(Array(MSHighlightColorNames().enumerated()), id: \.offset) { i, name in Text(name).tag(i) }
                    }
                }
                ForEach(params(t.kind), id: \.key) { p in
                    Slider(value: m.param(p.key), in: p.min...p.max) { Text(p.label) }
                }
                LabeledContent("Standard look") { Button("Reset") { m.resetEffect() } }
            } header: {
                Text(MSAnnotationName(t.kind))
            } footer: {
                Text(t === m.selected ? "Changes apply to the selected effect and to new ones of this kind."
                                      : "Drag over the image to add one with this look.")
            }
        } else {
            Section {
                LabeledContent("Effects on this image") {
                    HStack {
                        Text("\(m.annotations.count)").foregroundStyle(.secondary)
                        Button("Remove All") { m.removeAll() }.disabled(m.annotations.isEmpty)
                    }
                }
            } header: {
                Text("Effects")
            } footer: {
                Text("Pick Glass, Frost, Spotlight or Highlight in the toolbar, then drag over what you want to show off. Select an effect to tune it.")
            }
        }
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
                Canvas(m: m)
            }
        }
        .frame(minWidth: 560, minHeight: 420)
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
                        .disabled(m.selected == nil)
                        .help("Delete the selected effect (⌫)")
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
                    .buttonStyle(.borderedProminent)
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
        .navigationSubtitle(m.image.map { "\($0.width) × \($0.height)" } ?? "")
    }
}

@MainActor
enum EditorWindow {
    static func open(_ m: EditorModel) {
        let host = NSHostingController(rootView: EditorView(m: m))
        host.sceneBridgingOptions = [.toolbars, .title]
        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 1180, height: 760))
        w.center()
        w.tabbingMode = .disallowed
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

@_cdecl("MSUISelftestWindows")
public func MSUISelftestWindows(_ dir: NSString, _ shot: CGImage) {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        SettingsWindow.show()
        let m = EditorModel(image: shot, pixelScale: 1)
        m.annotations = [
            MSAnnotation(.annotateGlass, rect: CGRect(x: 0.26, y: 0.42, width: 0.22, height: 0.22)),
            MSAnnotation(.annotateFrost, rect: CGRect(x: 0.63, y: 0.40, width: 0.30, height: 0.25)),
        ]
        EditorWindow.open(m)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.2))
        let out = URL(fileURLWithPath: dir as String)
        var done = false
        Task { @MainActor in
            var n = 0
            for w in app.windows where w.isVisible {
                if let img = await GlassBaker.capture(w) {
                    try? MSPNGData(img).write(to: out.appendingPathComponent("window-\(n)-\(w.title.prefix(10).replacingOccurrences(of: " ", with: "_")).png"))
                }
                n += 1
            }
            var full = MSLayout()
            for (variant, name) in [(0, "clear"), (1, "regular")] {
                for a in m.annotations where a.kind == .annotateGlass { a.variant = variant }
                if let base = MSRenderStill(shot, 1, m.annotations, m.style, m.exportWidth, true, &full),
                   let baked = await GlassBaker.bake(base: base, layout: full, glass: m.glass) {
                    try? MSPNGData(baked).write(to: out.appendingPathComponent("glass-real-\(name).png"))
                    print("glass: captured real Liquid Glass (\(name)) \(baked.width)x\(baked.height)")
                } else {
                    print("glass: couldn't capture")
                }
            }
            done = true
        }
        while !done { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        for w in app.windows { w.close() }
    }
}
