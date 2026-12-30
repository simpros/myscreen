// The video editor's model: what's kept (trims, cuts), what plays faster (idle stretches), where the
// camera zooms (segments), and the composition that preview and export share.
// All times here are seconds into the raw recording ("source time") unless named otherwise.
import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct Span: Equatable {
    var a: Double
    var b: Double
    var length: Double { b - a }
    func contains(_ t: Double) -> Bool { t >= a && t < b }
}

struct ZoomSegment: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var zoom: Double
    var focus: CGPoint?  // nil: follow clicks and the caret (or hold); else pinned (normalized, top-left origin)
    var hold = false     // with no focus: stay where the segment's first click (or caret) was instead of following

    /// fx, fy as the planner reads them: a pinned point, -2 (hold) or -1 (follow).
    static let holdMark = -2.0
    var wireFocus: (Double, Double) {
        if let f = focus { return (Double(f.x), Double(f.y)) }
        return hold ? (Self.holdMark, Self.holdMark) : (-1, -1)
    }

    init(start: Double, end: Double, zoom: Double, focus: CGPoint?, hold: Bool = false) {
        self.start = start; self.end = end; self.zoom = zoom; self.focus = focus; self.hold = hold
    }

    init(start: Double, end: Double, zoom: Double, fx: Double, fy: Double) {
        self.init(start: start, end: end, zoom: zoom, focus: fx < 0 ? nil : CGPoint(x: fx, y: fy),
                  hold: fx < -1.5 && fx > -2.5)
    }
}

/// A stretch of the recording that plays faster.
struct SpeedSpan: Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var speed: Double
}

/// Everything the editor changes, as saved in the sidecar's "edits".
struct VideoEdits: Equatable {
    var trim: Span
    var splits: [Double] = []         // cut points; the pieces between them can be deleted
    var removed: [Span] = []          // deleted pieces (rippled out of the timeline)
    var segments: [ZoomSegment]?      // nil: the automatic ones
    var speedIdle = false             // detect idle stretches and speed them up
    var speedFactor = 4.0             // their speed, and a new speed-up's
    var idleMin = 1.5                 // seconds of stillness that count as idle
    var idleOff: [Double] = []        // starts of idle stretches left at normal speed (older sidecars)
    var speeds: [SpeedSpan]?          // nil: the automatic ones (from idle stretches)

    init(duration: Double) { trim = Span(a: 0, b: duration) }

    init(dict: [String: Any], duration: Double) {
        self.init(duration: duration)
        func span(_ v: Any?) -> Span? {
            guard let a = v as? [NSNumber], a.count == 2 else { return nil }
            return Span(a: a[0].doubleValue, b: a[1].doubleValue)
        }
        if let t = span(dict["trim"]) { trim = Span(a: max(0, t.a), b: min(duration, t.b)) }
        if trim.length <= 0.1 { trim = Span(a: 0, b: duration) }
        splits = (dict["splits"] as? [NSNumber])?.map(\.doubleValue) ?? []
        removed = (dict["removed"] as? [Any])?.compactMap(span) ?? []
        if let segs = dict["segments"] as? [[NSNumber]] {
            segments = segs.filter { $0.count == 5 }.map {
                ZoomSegment(start: $0[0].doubleValue, end: $0[1].doubleValue, zoom: $0[2].doubleValue,
                            fx: $0[3].doubleValue, fy: $0[4].doubleValue)
            }
        }
        speedIdle = (dict["speedIdle"] as? Bool) ?? false
        speedFactor = (dict["speedFactor"] as? NSNumber)?.doubleValue ?? 4
        idleOff = (dict["idleOff"] as? [NSNumber])?.map(\.doubleValue) ?? []
        idleMin = ((dict["idleMin"] as? NSNumber)?.doubleValue ?? 1.5).clamped(0.5, 10)
        if let sp = dict["speeds"] as? [[NSNumber]] {
            speeds = sp.filter { $0.count == 3 }.map {
                SpeedSpan(start: $0[0].doubleValue, end: $0[1].doubleValue, speed: $0[2].doubleValue.clamped(1, 16))
            }
        }
    }

    var dict: [String: Any] {
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        var d: [String: Any] = [
            "v": 1, "trim": [r(trim.a), r(trim.b)], "splits": splits.map(r), "removed": removed.map { [r($0.a), r($0.b)] },
            "speedIdle": speedIdle, "speedFactor": speedFactor, "idleOff": idleOff.map(r),
            "idleMin": r(idleMin),
        ]
        if let speeds { d["speeds"] = speeds.map { [r($0.start), r($0.end), r($0.speed)] as [Double] } }
        if let segments {
            d["segments"] = segments.map { [r($0.start), r($0.end), r($0.zoom), r($0.wireFocus.0), r($0.wireFocus.1)] as [Double] }
        }
        return d
    }
}

enum VideoSelection: Equatable {
    case none
    case segment(UUID)
    case speed(UUID)
    case piece(Double)  // the piece starting at this source time
}

enum VideoFormat: String { case mp4, gif }

/// The playhead, on its own so playback only redraws what shows it.
@MainActor
final class PlayClock: ObservableObject {
    @Published var source = 0.0   // recording seconds
    @Published var output = 0.0   // composition seconds
    @Published var playing = false
}

@MainActor
final class VideoModel: ObservableObject {
    let recording: MSRecording
    let asset: AVURLAsset
    let track: AVAssetTrack
    let player: AVPlayer
    let style: MSStyle
    let duration: Double
    weak var window: NSWindow?

    @Published private(set) var edits: VideoEdits
    @Published var selection = VideoSelection.none
    @Published private(set) var autoSegments: [ZoomSegment] = []
    @Published private(set) var idle: [Span] = []
    @Published private(set) var autoSpeeds: [SpeedSpan] = []
    private var idleMinLoaded = 0.0
    @Published private(set) var thumbnails: [CGImage?] = []
    let clock = PlayClock()
    var playhead: Double { clock.source }
    var outputTime: Double { clock.output }
    @Published private(set) var outputDuration = 0.0
    @Published var pickingFocus = false
    /// What an agent just did, shown over the video for a moment (Agent.swift).
    @Published var agentNote: String?
    private var agentNoteWork: DispatchWorkItem?

    func showAgentNote(_ s: String) {
        agentNote = s
        agentNoteWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.agentNote = nil } }
        agentNoteWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: w)
    }
    @Published var timelineZoom: CGFloat = 1     // 1 fits the whole clip
    /// About 100 points per second at the most.
    var maxTimelineZoom: CGFloat { max(1, CGFloat(visibleDuration) * 100 / 900) }
    @Published var progress: Double?
    @Published var progressTitle = ""
    @Published private(set) var layout = MSLayout()
    @AppStorage("video.copyFormat") var copyFormat = VideoFormat.mp4.rawValue

    private(set) var movie: MSEditedMovie?
    private(set) var frames = Data()
    private(set) var natural = CGSize(width: 1920, height: 1080)
    private(set) var audio: [AVAssetTrack] = []
    private(set) var camera: AVAssetTrack?
    private var ready = false
    /// The composition is built (edits and frames can be read and rendered).
    var isReady: Bool { movie != nil }
    /// Undo without a window (an agent editing headless, Agent.swift).
    var ownUndoManager: UndoManager?
    var undoManager: UndoManager? { window?.undoManager ?? ownUndoManager }
    private var timeObserver: Any?
    private var saveWork: DispatchWorkItem?
    private var cancel: (() -> Void)?
    private var restylePending = false

    init(recording: MSRecording, asset: AVURLAsset, track: AVAssetTrack, player: AVPlayer, style: MSStyle) {
        self.recording = recording
        self.asset = asset
        self.track = track
        self.player = player
        self.style = style
        let d = max(asset.duration.seconds, 0.1)  // loaded by MSOpenRecordingAsset
        duration = d
        edits = (recording.edits as? [String: Any]).map { VideoEdits(dict: $0, duration: d) } ?? VideoEdits(duration: d)
        refreshAutoSpeeds()  // detects the idle stretches
        autoSegments = Self.segments(MSAutoSegments(recording, style, duration))
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t) }
        }
        Task { await load() }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }

    /// Audio and webcam tracks, the frame size, thumbnails; then the first composition.
    private func load() async {
        audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        if let url = recording.cameraURL {
            camera = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first
        }
        if let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let s = size.applying(transform)
            natural = CGSize(width: abs(s.width), height: abs(s.height))
        }
        ready = true
        rebuild()
        await loadThumbnails()
    }

    private func loadThumbnails() async {
        let n = max(8, min(90, Int(duration * 2)))
        let gen = AVAssetImageGenerator(asset: asset)
        gen.maximumSize = CGSize(width: 240, height: 240)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(seconds: duration / Double(n) / 2, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = gen.requestedTimeToleranceBefore
        var thumbs = [CGImage?](repeating: nil, count: n)
        let times = (0..<n).map { CMTime(seconds: (Double($0) + 0.5) * duration / Double(n), preferredTimescale: 600) }
        for await r in gen.images(for: times) {
            guard let img = try? r.image else { continue }
            let i = Int((r.requestedTime.seconds / duration * Double(n)).rounded(.down))
            if i >= 0 && i < n { thumbs[i] = img }
        }
        thumbnails = thumbs
    }

    func thumbnail(at t: Double) -> CGImage? {
        guard !thumbnails.isEmpty else { return nil }
        let i = min(thumbnails.count - 1, max(0, Int(t / duration * Double(thumbnails.count))))
        return thumbnails[i] ?? thumbnails.compactMap { $0 }.first
    }

    static func spans(_ d: Data) -> [Span] {
        d.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: Double.self)
            return stride(from: 0, to: p.count - 1, by: 2).map { Span(a: p[$0], b: p[$0 + 1]) }
        }
    }

    static func segments(_ d: Data) -> [ZoomSegment] {
        d.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: Double.self), k = Int(MS_SEGMENT_STRIDE)
            return stride(from: 0, to: p.count - k + 1, by: k).map {
                ZoomSegment(start: p[$0], end: p[$0 + 1], zoom: p[$0 + 2], fx: p[$0 + 3], fy: p[$0 + 4])
            }
        }
    }

    // ---- The timeline's pieces ----

    /// The pieces between the cut points, deleted ones included.
    var allPieces: [Span] {
        let cuts = ([0, duration] + edits.splits.filter { $0 > 0.01 && $0 < duration - 0.01 }).sorted()
        return zip(cuts, cuts.dropFirst()).map { Span(a: $0, b: $1) }.filter { $0.length > 0.001 }
    }

    func isRemoved(_ p: Span) -> Bool { edits.removed.contains { $0.contains((p.a + p.b) / 2) } }

    /// What the timeline shows: the pieces still there, deleted ones rippled out.
    var pieces: [Span] { allPieces.filter { !isRemoved($0) } }

    /// The timeline's length (deleted pieces gone, sped-up ones at full length).
    var visibleDuration: Double { pieces.reduce(0) { $0 + $1.length } }

    /// Source time <-> timeline position.
    func visible(_ s: Double) -> Double {
        var v = 0.0
        for p in pieces {
            if s < p.a { return v }
            if s <= p.b { return v + s - p.a }
            v += p.length
        }
        return v
    }

    func source(_ v: Double) -> Double {
        var acc = 0.0
        let ps = pieces
        for p in ps {
            if v <= acc + p.length { return p.a + max(0, v - acc) }
            acc += p.length
        }
        return ps.last?.b ?? 0
    }

    var segments: [ZoomSegment] { edits.segments ?? autoSegments }
    var segmentsEdited: Bool { edits.segments != nil }

    /// The speed-ups: the editor's own, or the idle stretches (re-detected when the threshold changes).
    var speedSpans: [SpeedSpan] { edits.speeds ?? autoSpeeds }
    var speedsEdited: Bool { edits.speeds != nil }

    private func refreshAutoSpeeds() {
        if idleMinLoaded != edits.idleMin {
            idleMinLoaded = edits.idleMin
            idle = Self.spans(MSIdleRanges(recording, duration, edits.idleMin))
        }
        var out: [SpeedSpan] = []
        if edits.speedIdle {
            for s in idle where s.length > 0.3 && !edits.idleOff.contains(where: { abs($0 - s.a) < 0.01 }) {
                out.append(SpeedSpan(start: s.a, end: s.b, speed: edits.speedFactor))
            }
        }
        // Keep the ids, so a selected automatic speed-up stays selected.
        for i in out.indices where i < autoSpeeds.count { out[i].id = autoSpeeds[i].id }
        if out != autoSpeeds { autoSpeeds = out }
    }

    /// What plays: source start, end, speed per section, in order.
    var sections: [(Double, Double, Double)] {
        var out: [(Double, Double, Double)] = []
        let fast = speedSpans.filter { $0.end - $0.start > 0.02 && $0.speed > 1.001 }.sorted { $0.start < $1.start }
        for p in pieces {
            let k = Span(a: max(p.a, edits.trim.a), b: min(p.b, edits.trim.b))
            guard k.length > 0.02 else { continue }
            var t = k.a
            for f in fast where f.end > t && f.start < k.b {
                if f.start > t { out.append((t, f.start, 1)) }
                out.append((max(t, f.start), min(f.end, k.b), f.speed))
                t = min(f.end, k.b)
            }
            if k.b - t > 0.02 { out.append((t, k.b, 1)) }
        }
        return out.filter { $0.1 - $0.0 > 0.001 }
    }

    // ---- Changing things ----

    /// Make a change, undoably; `rebuildMovie` when what plays changes (not just the zoom).
    func change(_ name: String, rebuildMovie: Bool = true, _ f: (inout VideoEdits) -> Void) {
        let old = edits
        var e = edits
        f(&e)
        guard e != old else { return }
        set(e, rebuildMovie: rebuildMovie)
        registerUndo(name, old: old, rebuildMovie: rebuildMovie)
    }

    /// A drag in progress: no undo step per mouse move, the movie rebuilds once at the end.
    func live(_ f: (inout VideoEdits) -> Void) {
        var e = edits
        f(&e)
        if e != edits { edits = e }
    }

    /// The drag ended: one undo step back to `before`.
    func commit(_ name: String, from before: VideoEdits, rebuildMovie: Bool) {
        guard edits != before else { return }
        set(edits, rebuildMovie: rebuildMovie)
        registerUndo(name, old: before, rebuildMovie: rebuildMovie)
    }

    private func registerUndo(_ name: String, old: VideoEdits, rebuildMovie: Bool) {
        guard let um = undoManager else { return }
        let new = edits
        um.registerUndo(withTarget: self) { m in
            MainActor.assumeIsolated {
                m.set(old, rebuildMovie: rebuildMovie)
                m.registerUndo(name, old: new, rebuildMovie: rebuildMovie)
            }
        }
        um.setActionName(name)
    }

    private func set(_ e: VideoEdits, rebuildMovie: Bool) {
        edits = e
        refreshAutoSpeeds()
        if case .segment(let id) = selection, !segments.contains(where: { $0.id == id }) { selection = .none }
        if case .speed(let id) = selection, !speedSpans.contains(where: { $0.id == id }) { selection = .none }
        if case .piece(let a) = selection, !pieces.contains(where: { abs($0.a - a) < 0.0001 }) { selection = .none }
        if rebuildMovie { rebuild() } else { restyle() }
        scheduleSave()
    }

    /// Zoom segments as the editor's own (the first edit freezes the automatic ones).
    func editSegments(_ name: String, _ f: (inout [ZoomSegment]) -> Void) {
        let auto = autoSegments
        change(name, rebuildMovie: false) { e in
            var s = e.segments ?? auto
            f(&s)
            e.segments = s.sorted { $0.start < $1.start }
        }
    }

    func liveSegments(_ f: (inout [ZoomSegment]) -> Void) {
        let auto = autoSegments
        live { e in
            var s = e.segments ?? auto
            f(&s)
            e.segments = s
        }
        restyle()
    }

    var selectedSegment: ZoomSegment? {
        if case .segment(let id) = selection { return segments.first { $0.id == id } }
        return nil
    }

    var selectedPiece: Span? {
        if case .piece(let a) = selection { return pieces.first { abs($0.a - a) < 0.0001 } }
        return nil
    }

    /// Where a new segment fits around `t`: up to 2.5 s between its neighbors.
    func addSegment(at t: Double) {
        let segs = segments
        let lo = segs.filter { $0.end <= t + 0.001 }.map(\.end).max() ?? 0
        let hi = segs.filter { $0.start >= t - 0.001 }.map(\.start).min() ?? duration
        guard !segs.contains(where: { t > $0.start && t < $0.end }), hi - lo >= 0.4 else { NSSound.beep(); return }
        let len = min(2.5, hi - lo)
        let a = min(max(t - 0.3, lo), hi - len)
        let seg = ZoomSegment(start: a, end: a + len, zoom: style.zoom, focus: nil)
        editSegments("Add Zoom") { $0.append(seg) }
        selection = .segment(seg.id)
    }

    func resetSegments() {
        change("Reset Zoom", rebuildMovie: false) { $0.segments = nil }
        selection = .none
    }

    func splitAtPlayhead() {
        let t = playhead
        guard let p = pieces.first(where: { t > $0.a + 0.05 && t < $0.b - 0.05 }) else { NSSound.beep(); return }
        change("Split") { $0.splits.append(t) }
        selection = .piece(p.a)
    }

    func deleteSelection() {
        switch selection {
        case .segment(let id):
            editSegments("Delete Zoom") { $0.removeAll { $0.id == id } }
            selection = .none
        case .speed(let id):
            editSpeeds("Delete Speed-Up") { $0.removeAll { $0.id == id } }
            selection = .none
        case .piece:
            guard let p = selectedPiece, pieces.count > 1 else { NSSound.beep(); return }
            change("Delete") { $0.removed.append(p) }
            selection = .none
        case .none:
            NSSound.beep()
        }
    }

    // ---- Speed-ups ----

    /// Speed-ups as the editor's own (the first edit freezes the automatic ones).
    func editSpeeds(_ name: String, _ f: (inout [SpeedSpan]) -> Void) {
        let auto = autoSpeeds
        change(name) { e in
            var s = e.speeds ?? auto
            f(&s)
            e.speeds = s.sorted { $0.start < $1.start }
        }
    }

    /// A drag in progress: the timeline follows, the movie rebuilds on `commit`.
    func liveSpeeds(_ f: (inout [SpeedSpan]) -> Void) {
        let auto = autoSpeeds
        live { e in
            var s = e.speeds ?? auto
            f(&s)
            e.speeds = s
        }
    }

    var selectedSpeed: SpeedSpan? {
        if case .speed(let id) = selection { return speedSpans.first { $0.id == id } }
        return nil
    }

    /// A new speed-up around `t`: up to 2 s between its neighbors, at the default speed.
    func addSpeed(at t: Double) {
        let ss = speedSpans
        let lo = max(edits.trim.a, ss.filter { $0.end <= t + 0.001 }.map(\.end).max() ?? 0)
        let hi = min(edits.trim.b, ss.filter { $0.start >= t - 0.001 }.map(\.start).min() ?? duration)
        guard !ss.contains(where: { t > $0.start && t < $0.end }), hi - lo >= 0.4 else { NSSound.beep(); return }
        let len = min(2, hi - lo)
        let a = min(max(t - len / 2, lo), hi - len)
        let s = SpeedSpan(start: a, end: a + len, speed: max(1.5, edits.speedFactor))
        editSpeeds("Add Speed-Up") { $0.append(s) }
        selection = .speed(s.id)
    }

    func setSpeed(_ id: UUID, _ speed: Double) {
        editSpeeds("Speed") { s in if let i = s.firstIndex(where: { $0.id == id }) { s[i].speed = speed } }
    }

    func resetSpeeds() {
        change("Reset Speed-Ups") { $0.speeds = nil }
        selection = .none
    }

    /// Detection settings re-detect, replacing hand edits (undoably).
    func setSpeedIdle(_ on: Bool) { change(on ? "Speed Up Idle" : "Normal Speed") { $0.speedIdle = on; $0.speeds = nil } }
    func setIdleMin(_ s: Double) { change("Idle Threshold") { $0.idleMin = s; $0.speeds = nil } }
    /// The automatic speed-ups' speed (and a new one's); hand-edited ones keep their own.
    func setSpeedFactor(_ f: Double) { change("Speed") { $0.speedFactor = f } }

    // ---- Playback ----

    private func tick(_ t: CMTime) {
        if clock.playing != (player.rate != 0) { clock.playing = player.rate != 0 }
        guard let movie, !scrubbing, seeks == 0 else { return }
        clock.output = t.seconds.isFinite ? t.seconds : 0
        clock.source = movie.sourceTime(at: clock.output)
    }

    private var scrubbing = false
    private var seeks = 0  // in flight; the clock ignores the player until they land
    private var statusObservation: NSKeyValueObservation?

    func togglePlay() {
        if player.rate != 0 { player.pause() } else {
            if outputTime >= outputDuration - 0.05 { player.seek(to: .zero) }
            player.play()
        }
        clock.playing = player.rate != 0
    }

    func play(rate: Float) {
        player.rate = rate
        clock.playing = rate != 0
    }

    /// Move the playhead to a source time (snapping into what's kept).
    func seek(source s: Double, scrub: Bool = false) {
        scrubbing = scrub
        clock.source = min(max(s, 0), duration)
        guard let movie else { return }
        clock.output = movie.compositionTime(at: playhead)
        let tol = scrub ? CMTime(value: 1, timescale: 60) : .zero
        seeks += 1
        player.seek(to: CMTime(seconds: outputTime, preferredTimescale: 6000), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self { self.seeks = max(0, self.seeks - 1) } } }
        }
    }

    func endScrub() { scrubbing = false }

    func step(_ frames: Int) {
        player.pause()
        player.currentItem?.step(byCount: frames)
    }

    // ---- The composition ----

    private var sectionData: Data {
        var d = Data()
        for s in sections { for v: Double in [s.0, s.1, s.2] { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } } }
        return d
    }

    private var segmentData: Data? {
        guard let segs = edits.segments else { return nil }
        var d = Data()
        for s in segs.sorted(by: { $0.start < $1.start }) {
            for v: Double in [s.start, s.end, s.zoom, s.wireFocus.0, s.wireFocus.1] {
                withUnsafeBytes(of: v) { d.append(contentsOf: $0) }
            }
        }
        return d
    }

    /// What plays changed: a new composition and player item, at the same moment of the recording.
    func rebuild() {
        guard ready else { return }
        let at = playhead
        var error: NSError?
        if let m = MSMakeEditedMovie(recording, track, audio, camera, sectionData, &error) {
            movie = m
            outputDuration = m.duration
            replan()
            let item = AVPlayerItem(asset: m.composition)
            item.videoComposition = videoComposition(width: 1920)
            item.audioMix = m.audioMix
            item.audioTimePitchAlgorithm = .spectral
            let wasPlaying = player.rate != 0
            player.replaceCurrentItem(with: item)
            seek(source: at)
            // A seek before the item is ready can be dropped: seek again once it is.
            statusObservation = item.observe(\.status) { [weak self] it, _ in
                guard it.status == .readyToPlay else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === it else { return }
                    self.statusObservation = nil
                    if self.player.rate == 0 { self.seek(source: self.playhead) }
                } }
            }
            if wasPlaying { player.play() }
        } else {
            NSSound.beep()
        }
    }

    /// The look or the zoom changed: re-plan and swap the video composition.
    func restyle() {
        if restylePending { return }
        restylePending = true
        DispatchQueue.main.async { self.flushRestyle() }
    }

    /// Run a pending restyle now (before rendering frames from the plan).
    func flushRestyle() {
        guard restylePending else { return }
        restylePending = false
        guard movie != nil else { return }
        if !segmentsEdited {
            // Keep the ids, so a selected automatic segment stays selected.
            var segs = Self.segments(MSAutoSegments(recording, style, duration))
            for i in segs.indices where i < autoSegments.count { segs[i].id = autoSegments[i].id }
            autoSegments = segs
        }
        replan()
        player.currentItem?.videoComposition = videoComposition(width: 1920)
        if player.rate == 0 { seek(source: playhead) }
    }

    private func replan() {
        frames = MSPlanFramesWith(recording, style, duration, segmentData)
        layout = MSComputeLayout(natural, style, 1920)
    }

    func videoComposition(width: Double, render: Double = 0, fps: Double = MS_FPS) -> AVVideoComposition {
        movie!.videoComposition(withFrames: frames, style: style, width: width, renderWidth: render, fps: fps)
    }

    /// The camera at a source moment: center x, y and zoom (for drawing and picking on the frame).
    func camera(at s: Double) -> (Double, Double, Double) {
        frames.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: Double.self), k = Int(MS_FRAME_STRIDE), n = p.count / k
            guard n > 0 else { return (0.5, 0.5, 1) }
            let i = min(n - 1, max(0, Int((s * MS_FPS).rounded())))
            return (p[i * k], p[i * k + 1], max(1, p[i * k + 2]))
        }
    }

    // ---- Saving ----

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveNow() } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        recording.edits = edits.dict
        try? recording.saveSidecar()
    }

    // ---- Export and copy ----

    var title: String { recording.movieURL.deletingPathExtension().lastPathComponent }

    func export(_ format: VideoFormat) {
        guard let window, movie != nil else { return }
        let panel = NSSavePanel()
        let d = UserDefaults.standard
        let popup = NSPopUpButton()
        let fpsPopup = NSPopUpButton()
        var views: [NSView] = []
        switch format {
        case .mp4:
            panel.allowedContentTypes = [.mpeg4Movie]
            popup.addItems(withTitles: ["1080p", "1440p", "4K"])
            popup.selectItem(at: d.integer(forKey: "video.mp4Size"))
            views = [NSTextField(labelWithString: "Resolution:"), popup]
        case .gif:
            panel.allowedContentTypes = [.gif]
            popup.addItems(withTitles: ["640 px wide", "960 px wide", "1280 px wide"])
            popup.selectItem(at: d.object(forKey: "video.gifSize") == nil ? 1 : d.integer(forKey: "video.gifSize"))
            fpsPopup.addItems(withTitles: ["10 fps", "15 fps", "20 fps"])
            fpsPopup.selectItem(at: d.object(forKey: "video.gifFPS") == nil ? 1 : d.integer(forKey: "video.gifFPS"))
            views = [NSTextField(labelWithString: "Size:"), popup, NSTextField(labelWithString: "Frame rate:"), fpsPopup]
        }
        panel.nameFieldStringValue = title + "." + format.rawValue
        let acc = NSStackView(views: views)
        acc.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        panel.accessoryView = acc
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                let i = max(0, popup.indexOfSelectedItem)
                if format == .mp4 {
                    d.set(i, forKey: "video.mp4Size")
                    self.render(.mp4, to: url, size: i, fps: 1) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                } else {
                    let f = max(0, fpsPopup.indexOfSelectedItem)
                    d.set(i, forKey: "video.gifSize")
                    d.set(f, forKey: "video.gifFPS")
                    self.render(.gif, to: url, size: i, fps: f) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }
    }

    /// ⌘C: render to a temporary file and put the file on the pasteboard (pastes into Slack, Mail, Finder).
    func copy() {
        guard movie != nil else { return }
        let format = VideoFormat(rawValue: copyFormat) ?? .mp4
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MyScreen Copies", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(title + "." + format.rawValue)
        let d = UserDefaults.standard
        let size = format == .gif ? (d.object(forKey: "video.gifSize") == nil ? 1 : d.integer(forKey: "video.gifSize")) : 0
        let fps = d.object(forKey: "video.gifFPS") == nil ? 1 : d.integer(forKey: "video.gifFPS")
        render(format, to: url, size: size, fps: fps, copying: true) {
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if format == .gif, let data = try? Data(contentsOf: url) { item.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier)) }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([item])
        }
    }

    /// Render the edited movie to `url` with no UI (an agent's export). `size`, `fps`: indexes as in the export panel.
    func exportFile(_ format: VideoFormat, to url: URL, size: Int, fps: Int) async throws {
        flushRestyle()
        guard let movie else { throw NSError(domain: "MyScreen", code: 1, userInfo: [NSLocalizedDescriptionKey: "The recording isn't ready"]) }
        try? FileManager.default.removeItem(at: url)
        AppController.shared.busy += 1
        defer { AppController.shared.busy -= 1 }
        let vc: AVVideoComposition
        switch format {
        case .mp4: vc = videoComposition(width: [1920.0, 2560, 3840][min(2, max(0, size))])
        case .gif: vc = videoComposition(width: [640.0, 960, 1280][min(2, max(0, size))], fps: [10.0, 15, 20][min(2, max(0, fps))])
        }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            let finish: (Error?, Bool) -> Void = { e, cancelled in
                if let e { k.resume(throwing: e) }
                else if cancelled { k.resume(throwing: NSError(domain: "MyScreen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Export cancelled"])) }
                else { k.resume() }
            }
            switch format {
            case .mp4: _ = MSExportMovie(movie, vc, url) { e, c in finish(e, c) }
            case .gif: _ = MSExportGIF(movie, vc, url) { e, c, _ in finish(e, c) }
            }
        }
    }

    /// One frame of the edited movie, styled, at a recording moment (snapped into what's kept).
    func renderFrame(source s: Double, width: Double) async throws -> CGImage {
        flushRestyle()
        guard let movie else { throw NSError(domain: "MyScreen", code: 1, userInfo: [NSLocalizedDescriptionKey: "The recording isn't ready"]) }
        let gen = AVAssetImageGenerator(asset: movie.composition)
        gen.videoComposition = videoComposition(width: width)
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let t = min(movie.compositionTime(at: s), max(0, movie.duration - 1.0 / MS_FPS))
        return try await gen.image(at: CMTime(seconds: t, preferredTimescale: 6000)).image
    }

    private func render(_ format: VideoFormat, to url: URL, size: Int, fps: Int, copying: Bool = false, done: @escaping () -> Void) {
        guard let movie else { return }
        progress = 0
        progressTitle = copying ? "Preparing a copy…" : (format == .gif ? "Exporting GIF…" : "Exporting…")
        AppController.shared.busy += 1  // the window may close before the export finishes
        let finish: (Error?, Bool) -> Void = { error, cancelled in
            AppController.shared.busy -= 1
            self.progress = nil
            self.cancel = nil
            if let error { MSShowError(copying ? "Couldn't copy the recording" : "Export failed", error) }
            else if !cancelled { done() }
        }
        switch format {
        case .mp4:
            let widths: [Double] = [1920, 2560, 3840]
            let ex = MSExportMovie(movie, videoComposition(width: widths[min(2, size)]), url) { e, c in
                MainActor.assumeIsolated { finish(e, c) }
            }
            cancel = { ex.cancelExport() }
            poll { Double(ex.progress) }
        case .gif:
            let widths: [Double] = [640, 960, 1280]
            let rates: [Double] = [10, 15, 20]
            let p = MSExportGIF(movie, videoComposition(width: widths[min(2, size)], fps: rates[min(2, fps)]), url) { e, c, _ in
                MainActor.assumeIsolated { finish(e, c) }
            }
            cancel = { p.cancel() }
            poll { p.fractionCompleted }
        }
    }

    private func poll(_ value: @escaping () -> Double) {
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { t in
            MainActor.assumeIsolated {
                guard self.progress != nil else { t.invalidate(); return }
                self.progress = value()
            }
        }
    }

    func cancelExport() { cancel?() }
}

// ---- Window content ----

/// The video, with the timeline under it.
struct VideoEditorView: View {
    @ObservedObject var v: VideoModel

    var body: some View {
        VStack(spacing: 0) {
            VideoStage(v: v, clock: v.clock)
            Divider()
            ClipTimeline(v: v)
        }
        .background {
            // Keys for the timeline (no text fields here to steal them).
            Group {
                Button("Play/Pause") { v.togglePlay() }.keyboardShortcut(.space, modifiers: [])
                Button("Split") { v.splitAtPlayhead() }.keyboardShortcut("s", modifiers: [])
                Button("Split") { v.splitAtPlayhead() }.keyboardShortcut("b", modifiers: .command)
                Button("Delete") { v.deleteSelection() }.keyboardShortcut(.delete, modifiers: [])
                Button("Delete") { v.deleteSelection() }.keyboardShortcut(.deleteForward, modifiers: [])
                Button("Back") { v.play(rate: v.player.rate < 0 ? v.player.rate * 2 : -1) }.keyboardShortcut("j", modifiers: [])
                Button("Stop") { v.play(rate: 0) }.keyboardShortcut("k", modifiers: [])
                Button("Forward") { v.play(rate: v.player.rate > 0 ? min(v.player.rate * 2, 8) : 1) }.keyboardShortcut("l", modifiers: [])
                Button("Previous Frame") { v.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Next Frame") { v.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Add Zoom") { v.addSegment(at: v.playhead) }.keyboardShortcut("z", modifiers: [])
                Button("Add Speed-Up") { v.addSpeed(at: v.playhead) }.keyboardShortcut("f", modifiers: [])
                Button("Deselect") { v.pickingFocus = false; v.selection = .none }.keyboardShortcut(.escape, modifiers: [])
                Button("Zoom In") { v.timelineZoom = min(v.timelineZoom * 1.5, v.maxTimelineZoom) }.keyboardShortcut("=")
                Button("Zoom In") { v.timelineZoom = min(v.timelineZoom * 1.5, v.maxTimelineZoom) }.keyboardShortcut("+")
                Button("Zoom Out") { v.timelineZoom = max(v.timelineZoom / 1.5, 1) }.keyboardShortcut("-")
                Button("Zoom to Fit") { v.timelineZoom = 1 }.keyboardShortcut("0")
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
        .sheet(isPresented: Binding(get: { v.progress != nil }, set: { _ in })) {
            VStack(alignment: .leading, spacing: 12) {
                Text(v.progressTitle).font(.headline)
                ProgressView(value: v.progress ?? 0).frame(width: 300)
                HStack { Spacer(); Button("Cancel") { v.cancelExport() } }
            }
            .padding(20)
        }
    }
}

/// The player, framed like the screenshot canvas; click it to pick a zoom's focus point.
struct VideoStage: View {
    @ObservedObject var v: VideoModel
    @ObservedObject var clock: PlayClock

    var body: some View {
        GeometryReader { geo in
            let r = videoRect(geo.size)
            ZStack(alignment: .topLeading) {
                PlayerLayerView(player: v.player)
                    .frame(width: r.width, height: r.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
                    .offset(x: r.minX, y: r.minY)
                if let seg = v.selectedSegment, let f = seg.focus, v.playhead >= seg.start, v.playhead <= seg.end, let p = onScreen(f, r) {
                    FocusMarker().position(p).allowsHitTesting(false)
                }
                if v.pickingFocus {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .onTapGesture { p in pick(CGPoint(x: p.x, y: p.y), r); NSCursor.arrow.set() }
                        .onContinuousHover { if case .active = $0 { NSCursor.crosshair.set() } else { NSCursor.arrow.set() } }
                    Text("Click the video where this zoom should look")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .glassEffect(.regular, in: .capsule)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                } else if let note = v.agentNote {
                    Label(note, systemImage: "sparkles")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .glassEffect(.regular, in: .capsule)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.2), value: v.agentNote)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .frame(minHeight: 240)
    }

    private func videoRect(_ b: CGSize) -> CGRect {
        let L = v.layout
        let w0 = L.out_w > 0 ? L.out_w : 16, h0 = L.out_h > 0 ? L.out_h : 10
        let f = max(0.01, min((b.width - 48) / w0, (b.height - 40) / h0))
        let w = (w0 * f).rounded(), h = (h0 * f).rounded()
        return CGRect(x: ((b.width - w) / 2).rounded(), y: ((b.height - h) / 2).rounded(), width: w, height: h)
    }

    /// A focus point (recording-normalized) on screen, through the current zoom.
    private func onScreen(_ n: CGPoint, _ r: CGRect) -> CGPoint? {
        let L = v.layout
        guard L.out_w > 0 else { return nil }
        let (cx, cy, z) = v.camera(at: v.playhead)
        let u = (Double(n.x) - cx) * z + 0.5, w = (Double(n.y) - cy) * z + 0.5
        guard u >= 0, u <= 1, w >= 0, w <= 1 else { return nil }
        let f = r.width / L.out_w
        return CGPoint(x: r.minX + (L.x + u * L.w) * f, y: r.minY + (L.y + w * L.h) * f)
    }

    private func pick(_ p: CGPoint, _ r: CGRect) {
        let L = v.layout
        guard case .segment(let id) = v.selection, L.out_w > 0 else { v.pickingFocus = false; return }
        let f = r.width / L.out_w
        let u = (p.x / f - L.x) / L.w, w = (p.y / f - L.y) / L.h
        let (cx, cy, z) = v.camera(at: v.playhead)
        let n = CGPoint(x: min(max(cx + (u - 0.5) / z, 0), 1), y: min(max(cy + (w - 0.5) / z, 0), 1))
        v.editSegments("Set Focus") { segs in
            if let i = segs.firstIndex(where: { $0.id == id }) { segs[i].focus = n }
        }
        v.pickingFocus = false
    }
}

struct FocusMarker: View {
    var body: some View {
        ZStack {
            Circle().strokeBorder(.white, lineWidth: 2).frame(width: 26, height: 26)
            Circle().fill(Color.accentColor).frame(width: 8, height: 8)
        }
        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
    }
}

/// AVPlayerLayer without controls: the timeline is the transport.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let l = AVPlayerLayer(player: player)
        l.videoGravity = .resizeAspect
        v.layer = l
        v.wantsLayer = true
        return v
    }
    // Only on a real change: this runs on every playhead tick (30 Hz), and re-setting even the same player
    // re-attaches the layer's video pipeline.
    func updateNSView(_ v: NSView, context: Context) {
        guard let l = v.layer as? AVPlayerLayer, l.player !== player else { return }
        l.player = player
    }
}

// ---- Inspector ----

struct VideoInspector: View {
    @ObservedObject var v: VideoModel
    @State private var before: VideoEdits?

    var body: some View {
        Section {
            if let seg = v.selectedSegment {
                Slider(value: Binding(get: { seg.zoom }, set: { z in v.liveSegments { s in
                    if let i = s.firstIndex(where: { $0.id == seg.id }) { s[i].zoom = z } } }),
                       in: 1.1...4, onEditingChanged: { editing in
                           if editing { before = v.edits } else if let b = before { v.commit("Zoom Amount", from: b, rebuildMovie: false); before = nil }
                       }) {
                    Text("Zoom")
                }
                Picker("Focus", selection: Binding(get: { seg.focus != nil || v.pickingFocus ? 2 : (seg.hold ? 1 : 0) }, set: { k in
                    if k < 2 {
                        v.pickingFocus = false
                        v.editSegments(k == 0 ? "Follow Focus" : "Hold Focus") { s in
                            if let i = s.firstIndex(where: { $0.id == seg.id }) { s[i].focus = nil; s[i].hold = k == 1 }
                        }
                    } else {
                        if v.playhead < seg.start || v.playhead > seg.end { v.seek(source: (seg.start + seg.end) / 2) }
                        v.pickingFocus = true
                    }
                })) {
                    Text("Follow").tag(0)
                    Text("Hold").tag(1)
                    Text("Pick Point").tag(2)
                }
                .pickerStyle(.segmented)
                if seg.focus != nil || v.pickingFocus {
                    LabeledContent("Point") {
                        if v.pickingFocus {
                            Button("Cancel") { v.pickingFocus = false }
                        } else {
                            Button("Pick Again") {
                                if v.playhead < seg.start || v.playhead > seg.end { v.seek(source: (seg.start + seg.end) / 2) }
                                v.pickingFocus = true
                            }
                        }
                    }
                }
                LabeledContent("Time") {
                    Text("\(timecode(v.visible(seg.start))) – \(timecode(v.visible(seg.end)))").monospacedDigit().foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Delete Zoom", role: .destructive) { v.deleteSelection() }
                }
            }
            LabeledContent(v.segmentsEdited ? "Edited by hand" : "From your clicks and typing") {
                Button("Reset to Auto") { v.resetSegments() }.disabled(!v.segmentsEdited)
            }
        } header: {
            Text(v.selectedSegment == nil ? "Zoom segments" : "Zoom segment")
        } footer: {
            Text(v.selectedSegment == nil
                 ? "Drag a zoom on the timeline to move it, its ends to resize. Double-click the zoom track (or press Z) to add one."
                 : (v.pickingFocus ? "Click the video where this zoom should look." : "Follow tracks clicks, the caret and the cursor; Hold stays where the first click landed; Pick Point holds a spot you choose."))
        }
        Section {
            if let sp = v.selectedSpeed {
                Picker("Speed", selection: Binding(get: { sp.speed }, set: { v.setSpeed(sp.id, $0) })) {
                    ForEach(Self.speeds(including: sp.speed), id: \.self) { Text(Self.label($0)).tag($0) }
                }
                LabeledContent("Time") {
                    Text("\(timecode(v.visible(sp.start))) – \(timecode(v.visible(sp.end)))").monospacedDigit().foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Delete Speed-Up", role: .destructive) { v.deleteSelection() }
                }
            } else {
                Toggle(isOn: Binding(get: { v.edits.speedIdle }, set: { v.setSpeedIdle($0) })) {
                    Text("Speed up idle moments")
                    Text(v.idle.isEmpty ? "No idle stretches at this threshold" : "\(v.idle.count) stretch\(v.idle.count == 1 ? "" : "es") without clicks, typing or movement")
                }
                if v.edits.speedIdle {
                    Picker("Speed", selection: Binding(get: { v.edits.speedFactor }, set: { v.setSpeedFactor($0) })) {
                        ForEach(Self.speeds(including: v.edits.speedFactor), id: \.self) { Text(Self.label($0)).tag($0) }
                    }
                    Slider(value: Binding(get: { v.edits.idleMin }, set: { v.setIdleMin(($0 * 2).rounded() / 2) }), in: 0.5...6, step: 0.5) {
                        Text("Idle after")
                    } minimumValueLabel: { Text("0.5s") } maximumValueLabel: { Text("6s") }
                }
            }
            LabeledContent(v.speedsEdited ? "Edited by hand" : "From idle stretches") {
                Button("Reset to Auto") { v.resetSpeeds() }.disabled(!v.speedsEdited)
            }
            LabeledContent("Length") {
                Text("\(timecode(v.outputDuration)) of \(timecode(v.duration))").monospacedDigit().foregroundStyle(.secondary)
            }
        } header: {
            Text(v.selectedSpeed == nil ? "Timing" : "Speed-up")
        } footer: {
            Text(v.selectedSpeed != nil
                 ? "Drag the speed-up to move it, its ends to resize. ⌫ deletes it."
                 : "Drag the ends of the clip to trim. S splits at the playhead; select a piece and press ⌫ to cut it. "
                   + "Double-click the speed track (or press F) to add a speed-up; drag one to move or resize it."
                   + (v.speedsEdited ? " Changing the idle settings re-detects and replaces your edits." : ""))
        }
    }

    static let presets: [Double] = [1.5, 2, 3, 4, 6, 8, 12, 16]
    static func speeds(including s: Double) -> [Double] { presets.contains(s) ? presets : (presets + [s]).sorted() }
    static func label(_ s: Double) -> String { s == s.rounded() ? "\(Int(s))×" : String(format: "%g×", s) }
}

func timecode(_ t: Double) -> String {
    let t = max(0, t)
    let m = Int(t) / 60, s = t - Double(m * 60)
    return String(format: "%d:%04.1f", m, s)
}

// ---- Toolbar ----

struct VideoToolbarItems: View {
    @ObservedObject var v: VideoModel

    var body: some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([v.recording.movieURL]) } label: {
            Label("Show in Finder", systemImage: "folder")
        }
        .help("Show the raw recording in Finder")
        Menu {
            Picker("Copy As", selection: $v.copyFormat) {
                Text("MP4").tag(VideoFormat.mp4.rawValue)
                Text("GIF").tag(VideoFormat.gif.rawValue)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
        } primaryAction: {
            v.copy()
        }
        .help("Copy as \(v.copyFormat == VideoFormat.gif.rawValue ? "GIF" : "MP4") to paste into Slack, Mail or Finder (⌘C)")
        Menu {
            Button("Export MP4…") { v.export(.mp4) }
            Button("Export GIF…") { v.export(.gif) }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .help("Export as MP4 or GIF")
    }
}

// ---- Selftest hook (dev.m) ----

@_cdecl("MSUISelftestVideoWindow")
public func MSUISelftestVideoWindow(_ dir: NSString, _ movie: NSURL) -> Int32 {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let rec = MSRecording.loadMovie(movie as URL) else { return 30 }
        var model: EditorModel?
        MSOpenRecordingAsset(rec) { asset, track, _ in
            guard let asset, let track else { return }
            let m = EditorModel(recording: rec, asset: asset, track: track)
            EditorWindow.open(m)
            m.player?.pause()
            model = m
        }
        let deadline = Date(timeIntervalSinceNow: 10)
        while (model?.video?.thumbnails.isEmpty ?? true) && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        guard let m = model, let v = m.video, let w = m.window else { print("timeline window: didn't open"); return 31 }
        func fail(_ what: String) -> Int32 { print("timeline editor: \(what)"); w.close(); return 32 }
        // Edits from the sidecar: 0.3-9.7 kept, 5-6 cut, idle at 4x.
        guard abs(v.outputDuration - 5.4) < 0.02, v.pieces.count == 2 else { return fail("restored \(v.outputDuration)s, \(v.pieces.count) pieces") }
        // Split at 1.0 and 2.0, cut the second, undo it, redo it.
        let saved = v.edits
        v.seek(source: 1.0); v.splitAtPlayhead()
        v.seek(source: 2.0); v.splitAtPlayhead()
        guard v.pieces.count == 4, v.selectedPiece == Span(a: 1.0, b: 2.0) else { return fail("split: \(v.pieces)") }
        v.deleteSelection()
        guard abs(v.outputDuration - 4.4) < 0.02 else { return fail("cut: \(v.outputDuration)s") }
        w.undoManager?.undo()
        guard abs(v.outputDuration - 5.4) < 0.02 else { return fail("undo: \(v.outputDuration)s") }
        w.undoManager?.redo()
        guard abs(v.outputDuration - 4.4) < 0.02 else { return fail("redo: \(v.outputDuration)s") }
        // One stretch back to normal speed: 2.1 s of idle at 4x -> 1x (2.9-5.0 minus the cut 1-2 doesn't touch it).
        // The first idle stretch (2.9-6.65, minus the 5-6 cut: 2.75 s) back to normal speed.
        if let first = v.speedSpans.first { v.selection = .speed(first.id); v.deleteSelection() }
        guard v.speedsEdited else { return fail("speed-up delete didn't freeze the automatic ones") }
        let expected = v.sections.reduce(0) { $0 + ($1.1 - $1.0) / $1.2 }
        guard v.outputDuration - 4.4 > 2.75 * 0.75 - 0.05, abs(v.outputDuration - expected) < 0.005 else {
            return fail("speed-up removed: \(v.outputDuration)s, expected \(expected): \(v.sections)")
        }
        // Saved and read back.
        v.saveNow()
        guard let back = MSRecording.loadMovie(movie as URL)?.edits as? [String: Any],
              NSDictionary(dictionary: VideoEdits(dict: back, duration: v.duration).dict).isEqual(to: v.edits.dict)
        else { return fail("edits didn't round-trip") }
        // Back to what the screenshot shows.
        while w.undoManager?.canUndo == true { w.undoManager?.undo() }
        guard v.edits == saved else { return fail("undo all") }
        if let s = v.selectedSegment ?? v.segments.first { v.selection = .segment(s.id); v.seek(source: (s.start + s.end) / 2) }
        // A selected, pinned zoom under the playhead.
        if let s = v.segments.first {
            v.editSegments("Set Focus") { segs in segs[0].focus = CGPoint(x: 0.45, y: 0.4) }
            v.selection = .segment(v.segments[0].id)
            v.seek(source: (s.start + s.end) / 2)
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.0))
        print("timeline window: \(v.pieces.count) pieces, \(v.segments.count) zooms, \(v.speedSpans.count) sped up, output \(String(format: "%.2f", v.outputDuration))s")
        var done = false
        Task { @MainActor in
            if let img = await captureWindow(w) {
                try? MSPNGData(img).write(to: URL(fileURLWithPath: dir as String).appendingPathComponent("window-timeline.png"))
            }
            done = true
        }
        while !done { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        // What an agent's edit looks like (Agent.swift).
        v.showAgentNote("Add Speed-Up")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        done = false
        Task { @MainActor in
            if let img = await captureWindow(w) {
                try? MSPNGData(img).write(to: URL(fileURLWithPath: dir as String).appendingPathComponent("window-timeline-agent.png"))
            }
            done = true
        }
        while !done { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
        v.saveNow()
        w.close()
        return 0
    }
}
