// Agent control: an MCP server (JSON-RPC 2.0, one message per line) whose tools read and edit recordings
// through the same VideoModel the editor uses, so every edit is checked, undoable and saved to the sidecar.
// `MyScreen --mcp` serves it over stdio, editing headless. Times are seconds into the raw recording
// ("source time") unless a tool says otherwise.
import AppKit
import AVFoundation

enum AgentPrefs {
    static let enabledKey = "agent.enabled"
    /// Off until the person turns it on in Settings › Agents (MYSCREEN_AGENT=1 for dev builds).
    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey) || ProcessInfo.processInfo.environment["MYSCREEN_AGENT"] == "1"
    }
    static var executablePath: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
}

struct AgentError: Error { let message: String; init(_ m: String) { message = m } }

/// Where the tools find recordings: opened headless, or (in the app) the open editors.
@MainActor
protocol AgentHost: AnyObject {
    var live: Bool { get }
    /// The recording at `path`, or the one used last (live: the frontmost editor) when nil.
    func model(_ path: String?) async throws -> VideoModel
}

/// Opens recordings without windows; each keeps its own undo history.
@MainActor
final class HeadlessAgentHost: AgentHost {
    var live: Bool { false }
    private var models: [String: VideoModel] = [:]
    private var last: String?

    func model(_ path: String?) async throws -> VideoModel {
        guard let key = path.map(Agent.standardPath) ?? last else {
            throw AgentError("No recording given. Pass `path` (see list_recordings).")
        }
        if let m = models[key] { last = key; return m }
        let m = try await Agent.openModel(key)
        let um = UndoManager()
        um.groupsByEvent = false
        m.ownUndoManager = um
        models[key] = m
        last = key
        return m
    }
}

/// The running app: tools work on the editors the person sees, opening one when needed; undo is the window's.
@MainActor
final class LiveAgentHost: AgentHost {
    static let shared = LiveAgentHost()
    var live: Bool { true }
    private var last: String?

    static func key(_ p: String) -> String { URL(fileURLWithPath: Agent.standardPath(p)).resolvingSymlinksInPath().path }

    /// Open video editors, frontmost first.
    var editors: [EditorModel] {
        NSApp.orderedWindows.compactMap { ($0 as? EditorNSWindow)?.model }.filter { $0.video != nil }
    }

    func model(_ path: String?) async throws -> VideoModel {
        guard let path = path ?? last ?? editors.first?.recording?.movieURL.path else {
            throw AgentError("No recording is open in MyScreen. Pass `path` (see list_recordings) to open one.")
        }
        let k = Self.key(path)
        last = k
        if let v = editors.first(where: { $0.recording.map { Self.key($0.movieURL.path) } == k })?.video {
            try await Agent.waitReady(v)
            return v
        }
        guard FileManager.default.fileExists(atPath: k) else { throw AgentError("No file at \(path)") }
        guard let rec = MSRecording.loadMovie(URL(fileURLWithPath: k)) else { throw AgentError("Couldn't read \(path)") }
        let (asset, track) = try await Agent.openAsset(rec)
        let m = EditorModel(recording: rec, asset: asset, track: track)
        EditorWindow.open(m)
        m.player?.pause()
        guard let v = m.video else { throw AgentError("Couldn't open the editor") }
        try await Agent.waitReady(v)
        return v
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

@MainActor
enum Agent {
    static func standardPath(_ p: String) -> String {
        URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// A VideoModel on the movie at `path`, with its composition built.
    static func openModel(_ path: String) async throws -> VideoModel {
        guard FileManager.default.fileExists(atPath: path) else { throw AgentError("No file at \(path)") }
        guard let rec = MSRecording.loadMovie(URL(fileURLWithPath: path)) else { throw AgentError("Couldn't read \(path)") }
        let (asset, track) = try await openAsset(rec)
        let m = VideoModel(recording: rec, asset: asset, track: track, player: AVPlayer(), style: MSStyle.savedDefault())
        try await waitReady(m)
        return m
    }

    static func openAsset(_ rec: MSRecording) async throws -> (AVURLAsset, AVAssetTrack) {
        try await withCheckedThrowingContinuation { k in
            MSOpenRecordingAsset(rec) { asset, track, error in
                if let asset, let track { k.resume(returning: (asset, track)) }
                else { k.resume(throwing: AgentError("Couldn't open the movie: \(error?.localizedDescription ?? "no video track")")) }
            }
        }
    }

    static func waitReady(_ m: VideoModel) async throws {
        let deadline = Date(timeIntervalSinceNow: 20)
        while !m.isReady {
            if Date() > deadline { throw AgentError("The recording took too long to load") }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    /// Recordings in the captures folder (or `folder`), newest first.
    static func recordings(in folder: String?, limit: Int) -> [[String: Any]] {
        let dir = URL(fileURLWithPath: standardPath(folder ?? MSCaptureFolder()))
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        let movies = files.filter { ["mov", "mp4"].contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.contains(".camera.") }
            .filter { FileManager.default.fileExists(atPath: $0.deletingPathExtension().appendingPathExtension("myscreen.json").path) }
        let dated = movies.map { u -> (URL, Date, Int) in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return (u, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        let f = ISO8601DateFormatter()
        return dated.prefix(limit).map { u, d, s in
            ["path": u.path, "name": u.deletingPathExtension().lastPathComponent, "modified": f.string(from: d), "bytes": s]
        }
    }

    /// Milliseconds precision, printed as written (a Double would print 0.41999999999999998).
    static func r3(_ v: Double) -> NSDecimalNumber { NSDecimalNumber(string: String((v * 1000).rounded() / 1000)) }

    static func json(_ v: Any) -> String {
        guard JSONSerialization.isValidJSONObject(v),
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "\(v)" }
        return String(decoding: d, as: UTF8.self)
    }

    static func jpeg(_ img: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }
}

// ---- Describing a recording ----

extension VideoModel {
    func zoomJSON(_ s: ZoomSegment, _ i: Int) -> [String: Any] {
        let focus: Any = s.focus.map { ["x": Agent.r3(Double($0.x)), "y": Agent.r3(Double($0.y))] } ?? (s.hold ? "hold" : "follow")
        return ["index": i, "start": Agent.r3(s.start), "end": Agent.r3(s.end), "zoom": Agent.r3(s.zoom), "focus": focus]
    }

    /// The edit state, as the tools report it after every change.
    var agentState: [String: Any] {
        var out = 0.0
        let sections = sections.map { s -> [String: Any] in
            defer { out += (s.1 - s.0) / s.2 }
            return ["source_start": Agent.r3(s.0), "source_end": Agent.r3(s.1), "speed": Agent.r3(s.2), "output_start": Agent.r3(out)]
        }
        return [
            "path": recording.movieURL.path,
            "duration": Agent.r3(duration),
            "output_duration": Agent.r3(outputDuration),
            "trim": ["start": Agent.r3(edits.trim.a), "end": Agent.r3(edits.trim.b)],
            "cuts": edits.removed.map { ["start": Agent.r3($0.a), "end": Agent.r3($0.b)] },
            "zooms": segments.enumerated().map { zoomJSON($1, $0) },
            "zooms_edited": segmentsEdited,
            "speedups": speedSpans.enumerated().map { i, s in
                ["index": i, "start": Agent.r3(s.start), "end": Agent.r3(s.end), "speed": Agent.r3(s.speed)] as [String: Any]
            },
            "speedups_edited": speedsEdited,
            "idle_speedup": ["enabled": edits.speedIdle, "speed": Agent.r3(edits.speedFactor), "min_seconds": Agent.r3(edits.idleMin)],
            "sections": sections,
            "can_undo": undoManager?.canUndo ?? false,
            "can_redo": undoManager?.canRedo ?? false,
        ]
    }

    /// What happens in the recording: clicks, typing, stillness.
    var agentActivity: [String: Any] {
        var clicks: [[String: Any]] = []
        var typing: [[String: Any]] = []
        var burst: (a: Double, b: Double, n: Int, caret: (Double, Double)?)?
        func flush() {
            guard let b = burst else { return }
            var d: [String: Any] = ["start": Agent.r3(b.a), "end": Agent.r3(b.b), "keys": b.n]
            if let c = b.caret { d["caret"] = ["x": Agent.r3(c.0), "y": Agent.r3(c.1)] }
            d["text"] = typedText(b.a - 0.05, b.b + 0.05)
            typing.append(d)
            burst = nil
        }
        recording.events.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: Double.self), k = Int(MS_EVENT_STRIDE)
            for i in stride(from: 0, to: p.count - k + 1, by: k) {
                let t = p[i], x = p[i + 1], y = p[i + 2], kind = Int(p[i + 3])
                if kind == 1 { clicks.append(["t": Agent.r3(t), "x": Agent.r3(x), "y": Agent.r3(y)]) }
                if kind == 2 || kind == 3 {
                    if let b = burst, t - b.b > 1.5 { _ = b; flush() }
                    let caret = kind == 2 ? (x, y) : nil
                    if burst == nil { burst = (t, t, 0, caret) }
                    burst!.b = t; burst!.n += 1
                    if let caret { burst!.caret = caret }
                }
            }
        }
        flush()
        // Without events, keys alone still tell when there was typing.
        if typing.isEmpty, let first = recording.keys.first, let t0 = (first[0] as? NSNumber)?.doubleValue {
            let t1 = (recording.keys.last?[0] as? NSNumber)?.doubleValue ?? t0
            typing.append(["start": Agent.r3(t0), "end": Agent.r3(t1), "keys": recording.keys.count, "text": typedText(t0 - 0.05, t1 + 0.05)])
        }
        return [
            "clicks": Array(clicks.prefix(400)),
            "click_count": clicks.count,
            "typing": Array(typing.prefix(200)),
            "idle": idle.map { ["start": Agent.r3($0.a), "end": Agent.r3($0.b)] },
            "idle_min_seconds": Agent.r3(edits.idleMin),
        ]
    }

    /// Key presses between two times: typed characters as text, other keys as [Name].
    private func typedText(_ a: Double, _ b: Double) -> String {
        var s = ""
        for k in recording.keys {
            guard let t = (k[0] as? NSNumber)?.doubleValue, t >= a, t <= b, let label = k[1] as? String else { continue }
            if label == "Space" { s += " " } else if label.count == 1 { s += label } else { s += "[\(label)]" }
        }
        return s.count > 400 ? String(s.prefix(400)) + "…" : s
    }

    var agentSummary: [String: Any] {
        var d = agentState
        d["size"] = ["width": Int(natural.width), "height": Int(natural.height)]
        d["has_audio"] = !audio.isEmpty
        d["has_camera"] = camera != nil
        d["activity"] = agentActivity
        return d
    }
}

// ---- Tools ----

private func schema(_ props: [String: Any], required: [String] = []) -> [String: Any] {
    var p = props
    p["path"] = ["type": "string", "description": "The recording's movie file. Optional: defaults to the recording used last."]
    return ["type": "object", "properties": p, "required": required]
}
private let num: [String: Any] = ["type": "number"]
private func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
private let focusSchema: [String: Any] = [
    "description": "\"follow\" (track clicks, the caret and the cursor), \"hold\" (stay on the segment's first click or caret), or {\"x\", \"y\"} (a pinned point, 0..1 from the top left).",
    "oneOf": [["type": "string", "enum": ["follow", "hold"]],
              ["type": "object", "properties": ["x": num, "y": num], "required": ["x", "y"]]],
]
private let zoomItem: [String: Any] = [
    "type": "object",
    "properties": ["start": num, "end": num, "zoom": num("1.1 to 4; defaults to the look's zoom."), "focus": focusSchema],
    "required": ["start", "end"],
]
private let speedItem: [String: Any] = [
    "type": "object", "properties": ["start": num, "end": num, "speed": num("1 to 16.")], "required": ["start", "end", "speed"],
]

@MainActor
final class AgentTools {
    let host: AgentHost
    init(host: AgentHost) { self.host = host }

    var definitions: [[String: Any]] {
        let t: [[String: Any]] = [
            ["name": "list_recordings", "description": "Recordings in the MyScreen captures folder (or `folder`), newest first.",
             "inputSchema": ["type": "object", "properties": ["folder": ["type": "string"], "limit": ["type": "integer"]]]],
            ["name": "get_recording",
             "description": "Everything about a recording: duration, the current edits (trim, cuts, zoom segments, speed-ups, what plays as sections with output times) and what happens in it (clicks, typing with the typed text, idle stretches). All times are seconds into the raw recording. Call this first.",
             "inputSchema": schema([:])],
            ["name": "render_frames",
             "description": "Look at the edited, styled video: frames at raw-recording times (`times`), or at output times with timebase \"output\", or `count` frames spread over the output. Up to 12 per call.",
             "inputSchema": schema(["times": ["type": "array", "items": num], "timebase": ["type": "string", "enum": ["source", "output"]],
                                    "count": ["type": "integer"], "width": num("Pixels wide, 320 to 1920 (default 960).")])],
            ["name": "trim", "description": "Keep only start…end of the recording.",
             "inputSchema": schema(["start": num, "end": num], required: ["start", "end"])],
            ["name": "cut", "description": "Remove start…end from the video (rippled out, like deleting a piece on the timeline).",
             "inputSchema": schema(["start": num, "end": num], required: ["start", "end"])],
            ["name": "restore", "description": "Bring back cuts overlapping start…end.",
             "inputSchema": schema(["start": num, "end": num], required: ["start", "end"])],
            ["name": "set_zooms", "description": "Replace all zoom segments. They must not overlap. An empty list means no zooming.",
             "inputSchema": schema(["zooms": ["type": "array", "items": zoomItem]], required: ["zooms"])],
            ["name": "add_zoom", "description": "Add a zoom segment (it must not overlap another).",
             "inputSchema": schema(["start": num, "end": num, "zoom": num("1.1 to 4."), "focus": focusSchema], required: ["start", "end"])],
            ["name": "update_zoom", "description": "Change the zoom segment at `index` (from get_recording); omitted fields stay.",
             "inputSchema": schema(["index": ["type": "integer"], "start": num, "end": num, "zoom": num, "focus": focusSchema], required: ["index"])],
            ["name": "delete_zoom", "description": "Delete the zoom segment at `index`.",
             "inputSchema": schema(["index": ["type": "integer"]], required: ["index"])],
            ["name": "reset_zooms", "description": "Back to the automatic zoom segments (from clicks and typing).", "inputSchema": schema([:])],
            ["name": "set_speedups", "description": "Replace all speed-ups (stretches that play faster). They must not overlap.",
             "inputSchema": schema(["speedups": ["type": "array", "items": speedItem]], required: ["speedups"])],
            ["name": "add_speedup", "description": "Play start…end faster.",
             "inputSchema": schema(["start": num, "end": num, "speed": num("1.5 to 16 (default: the idle speed-up speed).")], required: ["start", "end"])],
            ["name": "update_speedup", "description": "Change the speed-up at `index`; omitted fields stay.",
             "inputSchema": schema(["index": ["type": "integer"], "start": num, "end": num, "speed": num], required: ["index"])],
            ["name": "delete_speedup", "description": "Delete the speed-up at `index`.",
             "inputSchema": schema(["index": ["type": "integer"]], required: ["index"])],
            ["name": "reset_speedups", "description": "Back to the automatic speed-ups (idle stretches, when idle speed-up is on).", "inputSchema": schema([:])],
            ["name": "idle_speedup",
             "description": "Automatically speed up idle stretches (no clicks, typing or movement). Changing `enabled` or `min_seconds` re-detects them and replaces hand-edited speed-ups.",
             "inputSchema": schema(["enabled": ["type": "boolean"], "speed": num("1.5 to 16."), "min_seconds": num("0.5 to 10: how long a pause must last.")])],
            ["name": "undo", "description": "Undo the last edit.", "inputSchema": schema([:])],
            ["name": "redo", "description": "Redo the last undone edit.", "inputSchema": schema([:])],
            ["name": "export",
             "description": "Render the edited video to a file. Returns its path.",
             "inputSchema": schema(["output": ["type": "string", "description": "File to write; defaults to \"<name> edited.<format>\" next to the recording."],
                                    "format": ["type": "string", "enum": ["mp4", "gif"]],
                                    "resolution": ["type": "string", "enum": ["1080p", "1440p", "4k"], "description": "MP4 only (default 1080p)."],
                                    "gif_width": ["type": "integer", "enum": [640, 960, 1280]], "gif_fps": ["type": "integer", "enum": [10, 15, 20]]])],
        ]
        return host.live ? t + liveDefinitions : t
    }

    /// Tools that drive the open editor (in the app only).
    private var liveDefinitions: [[String: Any]] {
        let time: [String: Any] = ["time": num, "timebase": ["type": "string", "enum": ["source", "output"]]]
        return [
            ["name": "list_open", "description": "Recordings open in MyScreen's editor, frontmost first, with their playheads.",
             "inputSchema": ["type": "object", "properties": [String: Any]()]],
            ["name": "open_recording", "description": "Open a recording in the editor so the person can watch you edit it (other tools open it too).",
             "inputSchema": schema([:], required: ["path"])],
            ["name": "seek", "description": "Move the editor's playhead (raw-recording time, or output time with timebase \"output\").",
             "inputSchema": schema(time, required: ["time"])],
            ["name": "play", "description": "Play the edited video in the editor (from `time` if given).", "inputSchema": schema(time)],
            ["name": "pause", "description": "Pause playback in the editor.", "inputSchema": schema([:])],
        ]
    }

    func call(_ name: String, _ a: [String: Any]) async throws -> [[String: Any]] {
        func text(_ v: Any) -> [[String: Any]] { [["type": "text", "text": v as? String ?? Agent.json(v)]] }
        if name == "list_recordings" {
            return text(Agent.recordings(in: a["folder"] as? String, limit: (a["limit"] as? Int) ?? 30))
        }
        if name == "list_open", let live = host as? LiveAgentHost {
            return text(live.editors.enumerated().compactMap { i, m -> [String: Any]? in
                guard let v = m.video else { return nil }
                return ["path": v.recording.movieURL.path, "title": v.title, "frontmost": i == 0,
                        "playhead": Agent.r3(v.playhead), "output_duration": Agent.r3(v.outputDuration), "playing": v.clock.playing]
            })
        }
        let v = try await host.model(a["path"] as? String)
        switch name {
        case "open_recording" where host.live:
            if let w = v.window { AppController.shared.bringForward(w) }
            return text(v.agentSummary)
        case "seek" where host.live, "play" where host.live:
            if let t = (a["time"] as? NSNumber)?.doubleValue {
                let s = (a["timebase"] as? String) == "output" ? (v.movie?.sourceTime(at: t) ?? t) : t
                v.seek(source: s)
            }
            if name == "play", !v.clock.playing { v.togglePlay() }
            return text(["playhead": Agent.r3(v.playhead), "output_time": Agent.r3(v.outputTime), "playing": name == "play"])
        case "pause" where host.live:
            v.play(rate: 0)
            return text(["playhead": Agent.r3(v.playhead), "playing": false])
        case "get_recording":
            return text(v.agentSummary)
        case "render_frames":
            return try await renderFrames(v, a)
        case "undo", "redo":
            guard let um = v.undoManager else { throw AgentError("Nothing to undo") }
            let note: String
            if name == "undo" { guard um.canUndo else { throw AgentError("Nothing to undo") }; note = um.undoMenuItemTitle; um.undo() }
            else { guard um.canRedo else { throw AgentError("Nothing to redo") }; note = um.redoMenuItemTitle; um.redo() }
            v.saveNow()
            if host.live { v.showAgentNote(note) }
            return text(v.agentState)
        case "export":
            return text(try await export(v, a))
        default:
            // Where the change is, so the editor can show it.
            var at = (a["start"] as? NSNumber)?.doubleValue
            if at == nil, let i = a["index"] as? Int {
                if name.hasSuffix("zoom"), i >= 0, i < v.segments.count { at = v.segments[i].start }
                if name.hasSuffix("speedup"), i >= 0, i < v.speedSpans.count { at = v.speedSpans[i].start }
            }
            try edit(v, name, a)
            v.saveNow()
            if host.live { reflect(v, name, at) }
            return text(v.agentState)
        }
    }

    /// In the editor: select what changed, move the playhead there, say what happened.
    private func reflect(_ v: VideoModel, _ name: String, _ at: Double?) {
        if let t = at {
            if name.hasSuffix("zoom"), !name.hasPrefix("delete"), let s = v.segments.first(where: { abs($0.start - t) < 0.002 }) {
                v.selection = .segment(s.id)
            } else if name.hasSuffix("speedup"), !name.hasPrefix("delete"), let s = v.speedSpans.first(where: { abs($0.start - t) < 0.002 }) {
                v.selection = .speed(s.id)
            } else {
                v.selection = .none
            }
            v.seek(source: min(max(t, 0), v.duration))
        }
        v.showAgentNote(v.undoManager?.undoActionName.nilIfEmpty ?? name)
    }

    // ---- Editing ----

    private func time(_ a: [String: Any], _ k: String, _ v: VideoModel) throws -> Double {
        guard let t = (a[k] as? NSNumber)?.doubleValue, t.isFinite else { throw AgentError("`\(k)` must be a number of seconds") }
        return min(max(t, 0), v.duration)
    }

    private func span(_ a: [String: Any], _ v: VideoModel, min len: Double = 0.1) throws -> Span {
        let s = Span(a: try time(a, "start", v), b: try time(a, "end", v))
        guard s.length >= len else { throw AgentError("end must be at least \(len)s after start (within 0…\(Agent.r3(v.duration)))") }
        return s
    }

    private func index(_ a: [String: Any], _ count: Int, _ what: String) throws -> Int {
        guard let i = a["index"] as? Int, i >= 0, i < count else { throw AgentError("No \(what) at that index (there are \(count))") }
        return i
    }

    private func focus(_ f: Any?, into s: inout ZoomSegment) throws {
        guard let f else { return }
        if let str = f as? String, str == "follow" || str == "hold" { s.focus = nil; s.hold = str == "hold"; return }
        if let d = f as? [String: Any], let x = (d["x"] as? NSNumber)?.doubleValue, let y = (d["y"] as? NSNumber)?.doubleValue {
            s.focus = CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1)); s.hold = false; return
        }
        throw AgentError("focus must be \"follow\", \"hold\" or {\"x\": 0..1, \"y\": 0..1}")
    }

    private func zoom(_ d: [String: Any], _ v: VideoModel, base: ZoomSegment? = nil) throws -> ZoomSegment {
        var s = base ?? ZoomSegment(start: 0, end: 0, zoom: v.style.zoom, focus: nil)
        if d["start"] != nil { s.start = try time(d, "start", v) }
        if d["end"] != nil { s.end = try time(d, "end", v) }
        if let z = (d["zoom"] as? NSNumber)?.doubleValue { s.zoom = min(max(z, 1.1), 4) }
        try focus(d["focus"], into: &s)
        guard s.end - s.start >= 0.3 else { throw AgentError("A zoom segment must last at least 0.3s") }
        return s
    }

    private func speed(_ d: [String: Any], _ v: VideoModel, base: SpeedSpan? = nil) throws -> SpeedSpan {
        var s = base ?? SpeedSpan(start: 0, end: 0, speed: max(1.5, v.edits.speedFactor))
        if d["start"] != nil { s.start = try time(d, "start", v) }
        if d["end"] != nil { s.end = try time(d, "end", v) }
        if let x = (d["speed"] as? NSNumber)?.doubleValue { s.speed = min(max(x, 1), 16) }
        guard s.end - s.start >= 0.2 else { throw AgentError("A speed-up must last at least 0.2s") }
        return s
    }

    private func noOverlap(_ spans: [(Double, Double)], _ what: String) throws {
        let s = spans.sorted { $0.0 < $1.0 }
        for (p, q) in zip(s, s.dropFirst()) where q.0 < p.1 - 0.001 {
            throw AgentError("\(what) \(Agent.r3(p.0))–\(Agent.r3(p.1)) and \(Agent.r3(q.0))–\(Agent.r3(q.1)) overlap")
        }
    }

    /// One edit, as one undo step.
    private func edit(_ v: VideoModel, _ name: String, _ a: [String: Any]) throws {
        // Its own top-level group: a window's undo manager groups by event, and no event ends this one.
        let um = v.undoManager
        let byEvent = um?.groupsByEvent ?? false
        if um?.groupingLevel == 0 { um?.groupsByEvent = false }
        um?.beginUndoGrouping()
        defer {
            um?.endUndoGrouping()
            if byEvent { um?.groupsByEvent = true }
        }
        switch name {
        case "trim":
            let s = try span(a, v, min: 0.5)
            guard v.pieces.contains(where: { min($0.b, s.b) - max($0.a, s.a) > 0.05 }) else { throw AgentError("That range is all cut") }
            v.change("Trim") { $0.trim = s }
        case "cut":
            let s = try span(a, v, min: 0.05)
            let left = v.pieces.reduce(0.0) { acc, p in
                let k = Span(a: max(p.a, v.edits.trim.a), b: min(p.b, v.edits.trim.b))
                return acc + max(0, k.length) - max(0, min(k.b, s.b) - max(k.a, s.a))
            }
            guard left > 0.1 else { throw AgentError("That would cut everything that's left") }
            v.change("Cut") { e in
                for t in [s.a, s.b] where t > 0.01 && t < v.duration - 0.01 && !e.splits.contains(where: { abs($0 - t) < 0.001 }) {
                    e.splits.append(t)
                }
                e.splits.sort()
                e.removed.append(s)
            }
        case "restore":
            let s = try span(a, v, min: 0)
            guard v.edits.removed.contains(where: { $0.a < s.b && $0.b > s.a }) else { throw AgentError("No cut overlaps that range") }
            v.change("Restore") { $0.removed.removeAll { $0.a < s.b && $0.b > s.a } }
        case "set_zooms":
            guard let list = a["zooms"] as? [[String: Any]] else { throw AgentError("`zooms` must be a list") }
            let segs = try list.map { try zoom($0, v) }
            try noOverlap(segs.map { ($0.start, $0.end) }, "Zooms")
            v.editSegments("Set Zooms") { $0 = segs }
        case "add_zoom":
            let s = try zoom(a, v)
            try noOverlap((v.segments + [s]).map { ($0.start, $0.end) }, "Zooms")
            v.editSegments("Add Zoom") { $0.append(s) }
        case "update_zoom":
            let segs = v.segments
            let i = try index(a, segs.count, "zoom")
            let s = try zoom(a, v, base: segs[i])
            var all = segs; all[i] = s
            try noOverlap(all.map { ($0.start, $0.end) }, "Zooms")
            v.editSegments("Change Zoom") { $0 = all }
        case "delete_zoom":
            let segs = v.segments
            let i = try index(a, segs.count, "zoom")
            v.editSegments("Delete Zoom") { $0.remove(at: i) }
        case "reset_zooms":
            v.resetSegments()
        case "set_speedups":
            guard let list = a["speedups"] as? [[String: Any]] else { throw AgentError("`speedups` must be a list") }
            let ss = try list.map { try speed($0, v) }
            try noOverlap(ss.map { ($0.start, $0.end) }, "Speed-ups")
            v.editSpeeds("Set Speed-Ups") { $0 = ss }
        case "add_speedup":
            let s = try speed(a, v)
            try noOverlap((v.speedSpans + [s]).map { ($0.start, $0.end) }, "Speed-ups")
            v.editSpeeds("Add Speed-Up") { $0.append(s) }
        case "update_speedup":
            let ss = v.speedSpans
            let i = try index(a, ss.count, "speed-up")
            var all = ss; all[i] = try speed(a, v, base: ss[i])
            try noOverlap(all.map { ($0.start, $0.end) }, "Speed-ups")
            v.editSpeeds("Change Speed-Up") { $0 = all }
        case "delete_speedup":
            let i = try index(a, v.speedSpans.count, "speed-up")
            v.editSpeeds("Delete Speed-Up") { $0.remove(at: i) }
        case "reset_speedups":
            v.resetSpeeds()
        case "idle_speedup":
            let on = a["enabled"] as? Bool
            let sp = (a["speed"] as? NSNumber).map { min(max($0.doubleValue, 1.5), 16) }
            let mn = (a["min_seconds"] as? NSNumber).map { min(max($0.doubleValue, 0.5), 10) }
            guard on != nil || sp != nil || mn != nil else { throw AgentError("Pass enabled, speed or min_seconds") }
            v.change("Idle Speed-Up") { e in
                if let on, on != e.speedIdle { e.speedIdle = on; e.speeds = nil }
                if let mn, mn != e.idleMin { e.idleMin = mn; e.speeds = nil }
                if let sp { e.speedFactor = sp }
            }
        default:
            throw AgentError("Unknown tool \(name)")
        }
    }

    // ---- Looking and exporting ----

    private func renderFrames(_ v: VideoModel, _ a: [String: Any]) async throws -> [[String: Any]] {
        guard let movie = v.movie else { throw AgentError("The recording isn't ready") }
        let width = min(max((a["width"] as? NSNumber)?.doubleValue ?? 960, 320), 1920)
        var sources: [Double]
        if let ts = a["times"] as? [NSNumber], !ts.isEmpty {
            let output = (a["timebase"] as? String) == "output"
            sources = ts.map { output ? movie.sourceTime(at: $0.doubleValue) : $0.doubleValue }
        } else {
            let n = min(max((a["count"] as? Int) ?? 6, 1), 12)
            sources = (0..<n).map { movie.sourceTime(at: (Double($0) + 0.5) * movie.duration / Double(n)) }
        }
        guard sources.count <= 12 else { throw AgentError("Up to 12 frames per call") }
        var content: [[String: Any]] = []
        for s in sources {
            let s = min(max(s, 0), v.duration)
            let img = try await v.renderFrame(source: s, width: width)
            guard let data = Agent.jpeg(img) else { continue }
            content.append(["type": "text", "text": "source \(Agent.r3(s))s = output \(Agent.r3(movie.compositionTime(at: s)))s"])
            content.append(["type": "image", "data": data.base64EncodedString(), "mimeType": "image/jpeg"])
        }
        return content
    }

    private func export(_ v: VideoModel, _ a: [String: Any]) async throws -> [String: Any] {
        let format = VideoFormat(rawValue: (a["format"] as? String) ?? "mp4") ?? .mp4
        let url: URL
        if let o = a["output"] as? String, !o.isEmpty {
            url = URL(fileURLWithPath: Agent.standardPath(o))
        } else {
            url = v.recording.movieURL.deletingLastPathComponent().appendingPathComponent("\(v.title) edited.\(format.rawValue)")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size: Int, fps: Int
        switch format {
        case .mp4:
            size = ["1080p": 0, "1440p": 1, "4k": 2][(a["resolution"] as? String)?.lowercased() ?? "1080p"] ?? 0
            fps = 0
        case .gif:
            size = [640: 0, 960: 1, 1280: 2][(a["gif_width"] as? Int) ?? 960] ?? 1
            fps = [10: 0, 15: 1, 20: 2][(a["gif_fps"] as? Int) ?? 15] ?? 1
        }
        try await v.exportFile(format, to: url, size: size, fps: fps)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return ["output": url.path, "format": format.rawValue, "bytes": bytes, "duration": Agent.r3(v.outputDuration)]
    }
}

// ---- MCP (JSON-RPC 2.0) ----

@MainActor
final class MCPServer {
    let tools: AgentTools
    init(host: AgentHost) { tools = AgentTools(host: host) }

    static let instructions = """
    MyScreen edits screen recordings. Start with list_recordings, then get_recording: it reports the current edits \
    and what happens in the recording (clicks, typing with the typed text, idle stretches). All times are seconds \
    into the raw recording unless a tool says otherwise. Use render_frames to look at the result before and after \
    changing things. Every edit is saved right away and can be undone; export renders the final MP4 or GIF.
    """

    /// One incoming message; the reply to send, if any.
    func handle(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8), let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return reply(NSNull(), error: (-32700, "Parse error"))
        }
        let id = msg["id"]
        let method = msg["method"] as? String ?? ""
        guard let id else { return nil }  // a notification (initialized, cancelled)
        let params = msg["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            return reply(id, result: [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "myscreen", "title": "MyScreen", "version": AgentPrefs.version],
                "instructions": Self.instructions + (tools.host.live ? " Edits show up live in the open MyScreen editor." : ""),
            ])
        case "ping":
            return reply(id, result: [:])
        case "tools/list":
            return reply(id, result: ["tools": tools.definitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard AgentPrefs.enabled else {
                return reply(id, result: toolError("Agent control is off. Turn it on in MyScreen › Settings › Agents."))
            }
            do {
                let content = try await tools.call(name, params["arguments"] as? [String: Any] ?? [:])
                return reply(id, result: ["content": content, "isError": false])
            } catch let e as AgentError {
                return reply(id, result: toolError(e.message))
            } catch {
                return reply(id, result: toolError(error.localizedDescription))
            }
        default:
            return reply(id, error: (-32601, "Method not found: \(method)"))
        }
    }

    private func toolError(_ m: String) -> [String: Any] { ["content": [["type": "text", "text": m]], "isError": true] }

    private func reply(_ id: Any, result: Any? = nil, error: (Int, String)? = nil) -> String? {
        var d: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let error { d["error"] = ["code": error.0, "message": error.1] } else { d["result"] = result ?? [:] }
        guard let out = try? JSONSerialization.data(withJSONObject: d, options: [.withoutEscapingSlashes]) else { return nil }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Reads lines from `fd` on a background thread and hands each to `onLine` on the main thread; `onEnd` at EOF.
final class LineReader: @unchecked Sendable {
    private let fd: Int32
    init(fd: Int32) { self.fd = fd }

    func start(onLine: @escaping @MainActor (String) -> Void, onEnd: @escaping @MainActor () -> Void) {
        let fd = self.fd
        Thread.detachNewThread {
            var buf = Data()
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(fd, &chunk, chunk.count)
                if n <= 0 { break }
                buf.append(contentsOf: chunk[0..<n])
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
                    buf.removeSubrange(buf.startIndex...nl)
                    if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                    DispatchQueue.main.async { MainActor.assumeIsolated { onLine(line) } }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { onEnd() } }
        }
    }
}

/// Write a whole line to `fd` (blocking; small writes, main thread).
func writeLine(_ s: String, to fd: Int32) -> Bool {
    let d = Array((s + "\n").utf8)
    var off = 0
    while off < d.count {
        let n = d.withUnsafeBytes { write(fd, $0.baseAddress! + off, $0.count - off) }
        if n <= 0 { if errno == EINTR { continue }; return false }
        off += n
    }
    return true
}

// ---- Live: the app serves agents on a local socket; `--mcp` bridges stdio to it ----

enum AgentSocket {
    /// ~/Library/Application Support/MyScreen/agent.sock (MYSCREEN_AGENT_SOCKET overrides, for tests).
    static var path: String {
        if let p = ProcessInfo.processInfo.environment["MYSCREEN_AGENT_SOCKET"], !p.isEmpty { return p }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("MyScreen/agent.sock").path
    }

    static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        a.sun_family = sa_family_t(AF_UNIX)
        a.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &a.sun_path) { buf in
            buf.copyBytes(from: bytes)
            buf[bytes.count] = 0
        }
        return a
    }

    static func withAddress<T>(_ a: inout sockaddr_un, _ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    static func noSigPipe(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    /// A connection to the running app, or nil.
    static func connect() -> Int32? {
        guard var a = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        noSigPipe(fd)
        if withAddress(&a, { Darwin.connect(fd, $0, $1) }) != 0 { close(fd); return nil }
        return fd
    }

    /// Start MyScreen (in the background) when this binary is its app bundle and it isn't running.
    @MainActor
    static func launchApp() -> Bool {
        let b = Bundle.main
        guard AgentPrefs.enabled, b.bundleURL.pathExtension == "app", let id = b.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != me }) else {
            return false
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.addsToRecentItems = false
        cfg.createsNewApplicationInstance = true  // this process is an instance of the app too
        var env = ["MYSCREEN_BACKGROUND": "1"]  // just the menu bar item, no capture bar
        if let s = ProcessInfo.processInfo.environment["MYSCREEN_AGENT_SOCKET"] { env["MYSCREEN_AGENT_SOCKET"] = s }
        cfg.environment = env
        NSWorkspace.shared.openApplication(at: b.bundleURL, configuration: cfg)
        return true
    }
}

/// In the app: accepts agent connections, each an MCP session on the open editors.
@MainActor
final class AgentSocketServer: ObservableObject {
    static let shared = AgentSocketServer()
    @Published private(set) var clients = 0
    @Published private(set) var listening = false
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    /// Listen while agent control is on.
    func update() { if AgentPrefs.enabled { start() } else { stop() } }

    private func start() {
        guard fd < 0 else { return }
        let path = AgentSocket.path
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let other = AgentSocket.connect() { close(other); return }  // another MyScreen serves already
        unlink(path)
        guard var a = AgentSocket.address(path) else { return }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return }
        guard AgentSocket.withAddress(&a, { bind(s, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(s, 8) == 0 else {
            close(s); return
        }
        _ = fcntl(s, F_SETFL, O_NONBLOCK)
        fd = s
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptAll() } }
        src.setCancelHandler { close(s) }
        src.resume()
        source = src
        listening = true
    }

    /// Stop accepting; connected agents stay until they hang up (their calls get "off" errors).
    private func stop() {
        guard fd >= 0 else { return }
        source?.cancel()
        source = nil
        fd = -1
        listening = false
        unlink(AgentSocket.path)
    }

    private func acceptAll() {
        while fd >= 0 {
            let c = accept(fd, nil, nil)
            if c < 0 { return }
            AgentSocket.noSigPipe(c)
            _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) & ~O_NONBLOCK)
            serve(c)
        }
    }

    private func serve(_ c: Int32) {
        clients += 1
        let server = MCPServer(host: LiveAgentHost.shared)
        var pending = 0, ended = false
        let finish = { [weak self] in close(c); self?.clients -= 1 }
        LineReader(fd: c).start(onLine: { line in
            pending += 1
            Task { @MainActor in
                let r = await server.handle(line)
                if let r, !ended { _ = writeLine(r, to: c) }
                pending -= 1
                if ended && pending == 0 { finish() }
            }
        }, onEnd: {
            ended = true
            if pending == 0 { finish() }
        })
    }
}

/// `--mcp`: relays stdio to the running app (starting it if needed), so edits happen live in its editors.
/// If the app goes away it reconnects, replaying the handshake, or falls back to editing headless.
@MainActor
final class MCPBridge {
    private let out: Int32
    private var sock: Int32 = -1
    private var local: MCPServer?
    private var connecting = false
    private var stdinEnded = false
    private var initLines: [String] = []          // initialize + initialized, replayed to a new connection
    private var initKey: String?
    private var outstanding: [String: Any] = [:]  // requests without a reply yet
    private var swallow: Set<String> = []         // replies to replayed requests
    private var queue: [String] = []              // waiting for a connection

    init(out: Int32) { self.out = out }

    private static func parse(_ line: String) -> [String: Any]? {
        line.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    private static func key(_ id: Any) -> String { "\(type(of: id)):\(id)" }

    func start() {
        if let fd = AgentSocket.connect() {
            attach(fd)
        } else if AgentSocket.launchApp() {
            connecting = true
            retry(until: Date(timeIntervalSinceNow: 10))
        } else {
            goLocal()
        }
        LineReader(fd: STDIN_FILENO).start(onLine: { [self] line in fromAgent(line) },
                                           onEnd: { [self] in stdinEnded = true; maybeExit() })
    }

    private func fromAgent(_ line: String) {
        let msg = Self.parse(line)
        let method = msg?["method"] as? String
        if method == "initialize" || method == "notifications/initialized" { initLines.append(line) }
        if let id = msg?["id"], method != nil {
            outstanding[Self.key(id)] = id
            if method == "initialize" { initKey = Self.key(id) }
        }
        forward(line)
    }

    private func forward(_ line: String) {
        if let local {
            Task { if let r = await local.handle(line) { self.toAgent(r) } }
            return
        }
        if connecting || sock < 0 { queue.append(line); return }
        if !writeLine(line, to: sock) { queue.append(line); dropped(sock) }
    }

    private func toAgent(_ line: String) {
        if let id = Self.parse(line)?["id"] {
            let k = Self.key(id)
            if swallow.remove(k) != nil { return }
            outstanding[k] = nil
        }
        _ = writeLine(line, to: out)
        maybeExit()
    }

    private func attach(_ fd: Int32) {
        sock = fd
        connecting = false
        LineReader(fd: fd).start(onLine: { [self] line in if sock == fd { toAgent(line) } },
                                 onEnd: { [self] in dropped(fd) })
        // A new connection after a drop: the handshake again (its reply is ours), then what waited.
        for l in initLines where !queue.contains(l) {
            if let id = Self.parse(l)?["id"], outstanding[Self.key(id)] == nil { swallow.insert(Self.key(id)) }
            _ = writeLine(l, to: fd)
        }
        let q = queue
        queue = []
        q.forEach(forward)
    }

    private func dropped(_ fd: Int32) {
        guard fd == sock else { return }
        close(fd)
        sock = -1
        // Whatever the app was doing is lost; say so rather than run it twice.
        for (k, id) in outstanding where k != initKey {
            outstanding[k] = nil
            let err: [String: Any] = ["jsonrpc": "2.0", "id": id,
                                      "result": ["content": [["type": "text", "text": "MyScreen quit while doing this. Try again."]], "isError": true]]
            if let d = try? JSONSerialization.data(withJSONObject: err) { _ = writeLine(String(decoding: d, as: UTF8.self), to: out) }
        }
        connecting = true
        retry(until: Date(timeIntervalSinceNow: 5))
        maybeExit()
    }

    private func retry(until deadline: Date) {
        if let fd = AgentSocket.connect() { attach(fd); return }
        if Date() > deadline { goLocal(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { self.retry(until: deadline) } }
    }

    /// No app to talk to: edit headless in this process.
    private func goLocal() {
        let server = MCPServer(host: HeadlessAgentHost())
        local = server
        connecting = false
        let q = queue
        queue = []
        let replay = initLines.filter { !q.contains($0) }
        Task {
            for l in replay { _ = await server.handle(l) }
            q.forEach(self.forward)
        }
    }

    private func maybeExit() {
        if stdinEnded && outstanding.isEmpty && queue.isEmpty { exit(0) }
    }
}

/// `MyScreen --mcp`: MCP over stdin/stdout, live in the app when it runs, else headless.
@_cdecl("msui_mcp_run")
public func msui_mcp_run() {
    MainActor.assumeIsolated {
        signal(SIGPIPE, SIG_IGN)
        // Keep stray prints off the protocol stream.
        let out = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let bridge = MCPBridge(out: out)
        bridge.start()
        app.run()
    }
}
