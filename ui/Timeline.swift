// The timeline under the video: transport, ruler, the clip (filmstrip, trims, cuts, sped-up
// stretches) and the zoom track (segments as glass pills). One drag gesture over the tracks does
// the hit testing, like the screenshot canvas, so every interaction is a plain mouse down/drag/up.
import AppKit
import SwiftUI

private enum Row {
    static let ruler: CGFloat = 20
    static let clip: CGFloat = 52
    static let gap: CGFloat = 8
    static let zoom: CGFloat = 26
    static let pad: CGFloat = 16   // left and right
    static var clipY: CGFloat { ruler + 2 }
    static var zoomY: CGFloat { clipY + clip + gap }
    static var height: CGFloat { zoomY + zoom + 12 }
}

struct ClipTimeline: View {
    @ObservedObject var v: VideoModel

    var body: some View {
        VStack(spacing: 6) {
            TransportBar(v: v, clock: v.clock)
            TimelineTracks(v: v).frame(height: Row.height)
        }
        .padding(.top, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct TransportBar: View {
    @ObservedObject var v: VideoModel
    @ObservedObject var clock: PlayClock

    var body: some View {
        HStack(spacing: 10) {
            Button { v.togglePlay() } label: {
                Image(systemName: clock.playing ? "pause.fill" : "play.fill").frame(width: 16)
            }
            .help(clock.playing ? "Pause (Space)" : "Play (Space)")
            Text("\(timecode(clock.output)) / \(timecode(v.outputDuration))")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button { v.splitAtPlayhead() } label: { Label("Split", systemImage: "scissors") }
                .help("Split at the playhead (S)")
            Button { v.addSegment(at: v.playhead) } label: { Label("Add Zoom", systemImage: "plus.magnifyingglass") }
                .help("Add a zoom at the playhead (Z)")
            Button { v.deleteSelection() } label: { Label("Delete", systemImage: "trash") }
                .help("Delete the selected piece or zoom (⌫)")
                .disabled(v.selection == .none)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .controlSize(.regular)
        .padding(.horizontal, Row.pad)
    }
}

struct TimelineTracks: View {
    @ObservedObject var v: VideoModel

    private enum Mode: Equatable {
        case none, scrub, trimStart, trimEnd
        case move(UUID, ZoomSegment, Double)  // segment, as it was, grab offset (timeline seconds)
        case resizeStart(UUID), resizeEnd(UUID)
        case ignore
    }
    @State private var mode = Mode.none
    @State private var before: VideoEdits?
    @State private var lastDown = (time: 0.0, at: CGPoint.zero)
    @State private var hover: CGPoint?
    @State private var pinchBase: CGFloat?

    var body: some View {
        GeometryReader { geo in
            // Zoomed in, the tracks get wider than the window and scroll sideways.
            let w = (geo.size.width * v.timelineZoom).rounded()
            ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in drawTracks(&ctx, size) }
                // Zoom segments: glass pills.
                ForEach(v.segments) { s in
                    let r = segmentRect(s, w)
                    if r.width > 1 { ZoomPill(segment: s, selected: v.selectedSegment?.id == s.id, width: r.width)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                    }
                }
                if let g = ghostRect(w) {
                    RoundedRectangle(cornerRadius: g.height / 2, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .overlay(Image(systemName: "plus").font(.caption.weight(.semibold)).foregroundStyle(.secondary))
                        .frame(width: g.width, height: g.height)
                        .offset(x: g.minX, y: g.minY)
                        .allowsHitTesting(false)
                }
                PlayheadLine(clock: v.clock, x: { x($0, w) }).allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if mode == .none { down(g.startLocation, w) }
                    dragged(g.location, w)
                }
                .onEnded { _ in up() })
            .onContinuousHover { phase in
                if case .active(let p) = phase { hover = p; setCursor(p, w) } else { hover = nil; NSCursor.arrow.set() }
            }
            .frame(width: w, height: geo.size.height)
            }
            .scrollIndicators(v.timelineZoom > 1 ? .automatic : .never)
            .simultaneousGesture(MagnifyGesture()
                .onChanged { g in
                    let base = pinchBase ?? v.timelineZoom
                    pinchBase = base
                    v.timelineZoom = (base * g.magnification).clamped(1, v.maxTimelineZoom)
                }
                .onEnded { _ in pinchBase = nil })
        }
    }

    // ---- Geometry ----

    private func scale(_ w: CGFloat) -> CGFloat { (w - 2 * Row.pad) / CGFloat(max(v.visibleDuration, 0.1)) }
    private func x(_ source: Double, _ w: CGFloat) -> CGFloat { Row.pad + CGFloat(v.visible(source)) * scale(w) }
    private func timeline(_ x: CGFloat, _ w: CGFloat) -> Double { Double((x - Row.pad) / scale(w)).clamped(0, v.visibleDuration) }
    private func src(_ x: CGFloat, _ w: CGFloat) -> Double { v.source(timeline(x, w)) }

    private func segmentRect(_ s: ZoomSegment, _ w: CGFloat) -> CGRect {
        let a = x(s.start, w), b = x(s.end, w)
        return CGRect(x: a, y: Row.zoomY + 2, width: max(0, b - a), height: Row.zoom - 4)
    }

    private func pieceRect(_ p: Span, _ w: CGFloat) -> CGRect {
        let a = x(p.a, w), b = x(p.b, w)
        return CGRect(x: a, y: Row.clipY, width: b - a, height: Row.clip).insetBy(dx: 1, dy: 0)
    }

    private func badgeRects(_ w: CGFloat) -> [(CGRect, Span, Bool)] {
        v.idleSpans.compactMap { s in
            let a = x(s.span.a, w), b = x(s.span.b, w)
            guard b - a > 30 else { return nil }
            let bw: CGFloat = 38
            return (CGRect(x: (a + b) / 2 - bw / 2, y: Row.clipY + Row.clip - 22, width: bw, height: 17), s.span, s.on)
        }
    }

    private func ghostRect(_ w: CGFloat) -> CGRect? {
        guard let h = hover, mode == .none, h.y >= Row.zoomY, h.y <= Row.zoomY + Row.zoom else { return nil }
        let t = src(h.x, w)
        if v.segments.contains(where: { t >= $0.start - 0.05 && t <= $0.end + 0.05 }) { return nil }
        return CGRect(x: h.x - 14, y: Row.zoomY + 2, width: 28, height: Row.zoom - 4)
    }

    // ---- Drawing ----

    private func drawTracks(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let w = size.width
        drawRuler(&ctx, w)
        // The zoom lane.
        let lane = CGRect(x: Row.pad, y: Row.zoomY, width: w - 2 * Row.pad, height: Row.zoom)
        ctx.fill(Path(roundedRect: lane, cornerRadius: Row.zoom / 2, style: .continuous), with: .color(.primary.opacity(0.05)))
        if v.segments.isEmpty {
            ctx.draw(Text("Double-click to add a zoom").font(.caption).foregroundStyle(.tertiary),
                     at: CGPoint(x: lane.midX, y: lane.midY))
        }

        // The clip: one rounded filmstrip per piece.
        let aspect = v.thumbnails.compactMap { $0 }.first.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1.6
        let tile = Row.clip * aspect
        let trim = v.edits.trim
        for p in v.pieces {
            let r = pieceRect(p, w)
            let shape = Path(roundedRect: r, cornerRadius: 7, style: .continuous)
            var c = ctx
            c.clip(to: shape)
            c.fill(shape, with: .color(.primary.opacity(0.12)))
            var tx = r.minX
            while tx < r.maxX {
                if let img = v.thumbnail(at: src(tx + tile / 2, w)) {
                    c.draw(Image(decorative: img, scale: 1), in: CGRect(x: tx, y: r.minY, width: tile, height: r.height))
                }
                tx += tile
            }
            // Sped-up stretches: hatched, with a badge.
            for s in v.idleSpans where s.span.b > p.a && s.span.a < p.b {
                let a = max(x(s.span.a, w), r.minX), b = min(x(s.span.b, w), r.maxX)
                let ir = CGRect(x: a, y: r.minY, width: b - a, height: r.height)
                if s.on {
                    c.fill(Path(ir), with: .color(.black.opacity(0.35)))
                    var stripes = Path()
                    var sx = ir.minX - ir.height
                    while sx < ir.maxX {
                        stripes.move(to: CGPoint(x: sx, y: ir.maxY))
                        stripes.addLine(to: CGPoint(x: sx + ir.height, y: ir.minY))
                        sx += 7
                    }
                    var hc = c
                    hc.clip(to: Path(ir))
                    hc.stroke(stripes, with: .color(.white.opacity(0.28)), lineWidth: 2)
                } else {
                    c.stroke(Path(ir.insetBy(dx: 1, dy: 1)), with: .color(.white.opacity(0.6)),
                             style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            // Trimmed away: dimmed.
            if trim.a > p.a { c.fill(Path(CGRect(x: r.minX, y: r.minY, width: x(min(trim.a, p.b), w) - r.minX, height: r.height)), with: .color(.black.opacity(0.62))) }
            if trim.b < p.b { let tb = x(max(trim.b, p.a), w); c.fill(Path(CGRect(x: tb, y: r.minY, width: r.maxX - tb, height: r.height)), with: .color(.black.opacity(0.62))) }
            ctx.stroke(shape, with: .color(.black.opacity(0.18)), lineWidth: 0.5)
            if v.selectedPiece == p {
                ctx.stroke(Path(roundedRect: r.insetBy(dx: 1.25, dy: 1.25), cornerRadius: 6, style: .continuous),
                           with: .color(.accentColor), lineWidth: 2.5)
            }
        }
        for (r, _, on) in badgeRects(w) {
            let cap = Path(roundedRect: r, cornerRadius: r.height / 2, style: .continuous)
            ctx.fill(cap, with: .color(on ? .black.opacity(0.6) : .white.opacity(0.75)))
            let label = on ? "\(Int(v.edits.speedFactor))×" : "1×"
            ctx.draw(Text(Image(systemName: on ? "forward.fill" : "play.fill")).font(.system(size: 7, weight: .bold))
                        .foregroundStyle(on ? .white : .black.opacity(0.7)), at: CGPoint(x: r.minX + 10, y: r.midY))
            ctx.draw(Text(label).font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(on ? .white : .black.opacity(0.7)), at: CGPoint(x: r.midX + 5, y: r.midY))
        }
        // Trim handles at both ends of what's kept.
        let dragging = mode == .trimStart || mode == .trimEnd
        for (i, t) in [trim.a, trim.b].enumerated() {
            let hx = x(t, w)
            let r = CGRect(x: i == 0 ? hx - 1 : hx - 9, y: Row.clipY - 1, width: 10, height: Row.clip + 2)
            let p = Path(roundedRect: r, cornerRadius: 4, style: .continuous)
            var sc = ctx
            sc.addFilter(.shadow(color: .black.opacity(0.35), radius: 2, y: 1))
            sc.fill(p, with: .color(dragging ? .yellow : Color(white: 0.97)))
            var grip = Path()
            grip.move(to: CGPoint(x: r.midX, y: r.midY - 8))
            grip.addLine(to: CGPoint(x: r.midX, y: r.midY + 8))
            ctx.stroke(grip, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }

    private func drawRuler(_ ctx: inout GraphicsContext, _ w: CGFloat) {
        let k = scale(w)
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = steps.first { CGFloat($0) * k >= 64 } ?? 600
        let minor = step / (step >= 10 ? 5 : (step == 2 ? 4 : 5))
        var ticks = Path()
        var t = 0.0
        while t <= v.visibleDuration + 0.0001 {
            let px = Row.pad + CGFloat(t) * k
            let major = abs((t / step).rounded() * step - t) < 0.0001
            ticks.move(to: CGPoint(x: px, y: Row.ruler - (major ? 7 : 3)))
            ticks.addLine(to: CGPoint(x: px, y: Row.ruler))
            if major && px < w - Row.pad - 22 {
                let m = Int(t.rounded()) / 60, s = t - Double(m * 60)
                let label = step < 1 ? String(format: "%d:%04.1f", m, s) : String(format: "%d:%02d", m, Int(s.rounded()))
                ctx.draw(Text(label).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: px + 3, y: 6), anchor: .leading)
            }
            t += minor
        }
        ctx.stroke(ticks, with: .color(.secondary.opacity(0.6)), lineWidth: 1)
    }

    // ---- Mouse ----

    private enum Hit { case ruler, trimStart, trimEnd, badge(Span, Bool), piece(Span), segEdge(UUID, Bool), segBody(UUID), zoomLane, nothing }

    private func hit(_ p: CGPoint, _ w: CGFloat) -> Hit {
        if p.y < Row.clipY { return .ruler }
        if p.y < Row.clipY + Row.clip {
            let trim = v.edits.trim
            let ta = x(trim.a, w), tb = x(trim.b, w)
            if abs(p.x - (ta + 4)) <= 8 { return .trimStart }
            if abs(p.x - (tb - 4)) <= 8 { return .trimEnd }
            if let b = badgeRects(w).first(where: { $0.0.insetBy(dx: -3, dy: -3).contains(p) }) { return .badge(b.1, b.2) }
            if let piece = v.pieces.first(where: { pieceRect($0, w).insetBy(dx: -1, dy: 0).contains(CGPoint(x: p.x, y: Row.clipY + 1)) }) {
                return .piece(piece)
            }
            return .nothing
        }
        if p.y >= Row.zoomY - 2 && p.y <= Row.zoomY + Row.zoom + 2 {
            // The selected one wins where pills touch.
            let order = v.segments.sorted { a, _ in a.id == v.selectedSegment?.id }
            for s in order {
                let r = segmentRect(s, w)
                guard r.insetBy(dx: -5, dy: -3).contains(p) else { continue }
                let edge = min(7, r.width / 4)
                if p.x <= r.minX + edge { return .segEdge(s.id, true) }
                if p.x >= r.maxX - edge { return .segEdge(s.id, false) }
                return .segBody(s.id)
            }
            return .zoomLane
        }
        return .nothing
    }

    private func setCursor(_ p: CGPoint, _ w: CGFloat) {
        switch hit(p, w) {
        case .trimStart, .trimEnd, .segEdge: NSCursor.resizeLeftRight.set()
        case .segBody: NSCursor.openHand.set()
        case .badge: NSCursor.pointingHand.set()
        default: NSCursor.arrow.set()
        }
    }

    private func down(_ p: CGPoint, _ w: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        let double = now - lastDown.time < NSEvent.doubleClickInterval && hypot(p.x - lastDown.at.x, p.y - lastDown.at.y) < 5
        lastDown = (now, p)
        v.pickingFocus = false
        before = v.edits
        switch hit(p, w) {
        case .ruler, .nothing:
            mode = .scrub
            v.player.pause()
        case .trimStart:
            mode = .trimStart
            v.player.pause()
        case .trimEnd:
            mode = .trimEnd
            v.player.pause()
        case .badge(let s, let on):
            v.setIdle(s, on: !on)
            mode = .ignore
        case .piece(let piece):
            v.selection = .piece(piece.a)
            mode = .scrub
            v.player.pause()
        case .segEdge(let id, let start):
            v.selection = .segment(id)
            mode = start ? .resizeStart(id) : .resizeEnd(id)
        case .segBody(let id):
            v.selection = .segment(id)
            guard let s = v.segments.first(where: { $0.id == id }) else { mode = .ignore; return }
            if double {
                v.seek(source: (s.start + s.end) / 2)
                mode = .ignore
                return
            }
            mode = .move(id, s, timeline(p.x, w) - v.visible(s.start))
            NSCursor.closedHand.set()
        case .zoomLane:
            v.selection = .none
            if double { v.addSegment(at: src(p.x, w)); mode = .ignore } else { mode = .scrub; v.player.pause() }
        }
    }

    private func dragged(_ p: CGPoint, _ w: CGFloat) {
        let t = src(p.x, w)
        switch mode {
        case .scrub:
            v.seek(source: t, scrub: true)
        case .trimStart:
            let a = min(t, v.edits.trim.b - 0.5)
            v.live { $0.trim.a = max(0, a) }
            v.seek(source: max(0, a), scrub: true)
        case .trimEnd:
            let b = max(t, v.edits.trim.a + 0.5)
            v.live { $0.trim.b = min(v.duration, b) }
            v.seek(source: min(v.duration, b) - 0.001, scrub: true)
        case .move(let id, let s0, let grab):
            let len = s0.end - s0.start
            let (lo, hi) = neighbors(id)
            let start = v.source(max(0, timeline(p.x, w) - grab)).clamped(lo, max(lo, hi - len))
            v.liveSegments { segs in
                if let i = segs.firstIndex(where: { $0.id == id }) { segs[i].start = start; segs[i].end = start + len }
            }
        case .resizeStart(let id):
            let (lo, _) = neighbors(id)
            v.liveSegments { segs in
                if let i = segs.firstIndex(where: { $0.id == id }) { segs[i].start = t.clamped(lo, segs[i].end - 0.3) }
            }
        case .resizeEnd(let id):
            let (_, hi) = neighbors(id)
            v.liveSegments { segs in
                if let i = segs.firstIndex(where: { $0.id == id }) { segs[i].end = t.clamped(segs[i].start + 0.3, hi) }
            }
        default:
            break
        }
    }

    /// The free room around a segment: the previous one's end and the next one's start.
    private func neighbors(_ id: UUID) -> (Double, Double) {
        let segs = v.segments.sorted { $0.start < $1.start }
        guard let i = segs.firstIndex(where: { $0.id == id }) else { return (0, v.duration) }
        return (i > 0 ? segs[i - 1].end : 0, i + 1 < segs.count ? segs[i + 1].start : v.duration)
    }

    private func up() {
        if let before {
            switch mode {
            case .trimStart, .trimEnd: v.commit("Trim", from: before, rebuildMovie: true)
            case .move: v.commit("Move Zoom", from: before, rebuildMovie: false)
            case .resizeStart, .resizeEnd: v.commit("Resize Zoom", from: before, rebuildMovie: false)
            default: break
            }
        }
        if mode == .scrub || mode == .trimStart || mode == .trimEnd { v.endScrub() }
        mode = .none
        before = nil
    }
}

/// The red playhead across the ruler and both tracks.
struct PlayheadLine: View {
    @ObservedObject var clock: PlayClock
    let x: (Double) -> CGFloat

    var body: some View {
        Canvas { ctx, _ in
            let px = x(clock.source).rounded() + 0.5
            var line = Path()
            line.move(to: CGPoint(x: px, y: 8))
            line.addLine(to: CGPoint(x: px, y: Row.zoomY + Row.zoom + 4))
            var c = ctx
            c.addFilter(.shadow(color: .black.opacity(0.3), radius: 1.5))
            c.stroke(line, with: .color(.red), lineWidth: 1.5)
            var knob = Path()
            knob.move(to: CGPoint(x: px - 6, y: 2))
            knob.addLine(to: CGPoint(x: px + 6, y: 2))
            knob.addLine(to: CGPoint(x: px + 6, y: 9))
            knob.addLine(to: CGPoint(x: px, y: 15))
            knob.addLine(to: CGPoint(x: px - 6, y: 9))
            knob.closeSubpath()
            c.fill(knob, with: .color(.red))
        }
    }
}

/// A zoom segment: tinted glass with its amount, a pin when its focus is fixed.
struct ZoomPill: View {
    let segment: ZoomSegment
    let selected: Bool
    let width: CGFloat

    var body: some View {
        let tint = Color(red: 0.45, green: 0.36, blue: 0.95)
        HStack(spacing: 3) {
            if width > 44 { Image(systemName: segment.focus != nil ? "scope" : (segment.hold ? "pin.fill" : "plus.magnifyingglass")) }
            if width > 70 { Text(String(format: "%.1f×", segment.zoom)).monospacedDigit() }
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The color is painted, not only tinted glass: glass tints wash out in inactive windows.
        .background(Capsule().fill(LinearGradient(colors: [tint.opacity(selected ? 0.95 : 0.78), tint.opacity(selected ? 0.85 : 0.62)],
                                                  startPoint: .top, endPoint: .bottom)))
        .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08)], startPoint: .top,
                                                       endPoint: .bottom), lineWidth: 0.75))
        .glassEffect(.regular.tint(tint), in: .capsule)
        .overlay {
            if selected {
                Capsule().strokeBorder(.white, lineWidth: 1.5)
                HStack {
                    Capsule().fill(.white).frame(width: 3, height: 10)
                    Spacer()
                    Capsule().fill(.white).frame(width: 3, height: 10)
                }
                .padding(.horizontal, 5)
            }
        }
        .allowsHitTesting(false)
    }
}

extension Comparable {
    func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}
