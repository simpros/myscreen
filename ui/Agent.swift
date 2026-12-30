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
        return t
    }

    func call(_ name: String, _ a: [String: Any]) async throws -> [[String: Any]] {
        func text(_ v: Any) -> [[String: Any]] { [["type": "text", "text": v as? String ?? Agent.json(v)]] }
        if name == "list_recordings" {
            return text(Agent.recordings(in: a["folder"] as? String, limit: (a["limit"] as? Int) ?? 30))
        }
        let v = try await host.model(a["path"] as? String)
        switch name {
        case "get_recording":
            return text(v.agentSummary)
        case "render_frames":
            return try await renderFrames(v, a)
        case "undo", "redo":
            guard let um = v.undoManager else { throw AgentError("Nothing to undo") }
            if name == "undo" { guard um.canUndo else { throw AgentError("Nothing to undo") }; um.undo() }
            else { guard um.canRedo else { throw AgentError("Nothing to redo") }; um.redo() }
            v.saveNow()
            return text(v.agentState)
        case "export":
            return text(try await export(v, a))
        default:
            try edit(v, name, a)
            v.saveNow()
            return text(v.agentState)
        }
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
        let um = v.undoManager
        um?.beginUndoGrouping()
        defer { um?.endUndoGrouping() }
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

/// `MyScreen --mcp`: serve MCP over stdin/stdout.
@_cdecl("msui_mcp_run")
public func msui_mcp_run() {
    MainActor.assumeIsolated {
        signal(SIGPIPE, SIG_IGN)
        // Keep stray prints off the protocol stream.
        let out = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let server = MCPServer(host: HeadlessAgentHost())
        // At EOF, finish what's in flight (an export) before exiting.
        var pending = 0, ended = false
        LineReader(fd: STDIN_FILENO).start(onLine: { line in
            pending += 1
            Task { @MainActor in
                if let r = await server.handle(line) { _ = writeLine(r, to: out) }
                pending -= 1
                if ended && pending == 0 { exit(0) }
            }
        }, onEnd: {
            ended = true
            if pending == 0 { exit(0) }
        })
        app.run()
    }
}
