// Settings, laid out like System Settings: a sidebar of panes, each a grouped Form.
import AppKit
import AVFoundation
import ServiceManagement
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case general, shortcuts, screenshots, recording, agents, about
    var id: Self { self }
    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Keyboard Shortcuts"
        case .screenshots: "Screenshots"
        case .recording: "Recording"
        case .agents: "Agents"
        case .about: "About"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .shortcuts: "command"
        case .screenshots: "camera.fill"
        case .recording: "video.fill"
        case .agents: "sparkles"
        case .about: "info"
        }
    }
    /// Optical size of the glyph inside the tile: wide glyphs need less height to look as big.
    var glyph: CGSize {
        switch self {
        case .general: CGSize(width: 13, height: 13)
        case .shortcuts: CGSize(width: 11, height: 11)
        case .screenshots: CGSize(width: 13, height: 11)
        case .recording: CGSize(width: 14, height: 10)
        case .agents: CGSize(width: 13, height: 13)
        case .about: CGSize(width: 6, height: 12)
        }
    }
    var color: Color {
        switch self {
        case .general: .gray
        case .shortcuts: .blue
        case .screenshots: .purple
        case .recording: .red
        case .agents: .indigo
        case .about: .gray
        }
    }
}

/// The colored rounded-square icons System Settings uses in its sidebar.
struct PaneIcon: View {
    let pane: Pane
    var body: some View {
        // Fit the glyph to a fixed box and center it geometrically, not on the text baseline.
        Image(systemName: pane.symbol)
            .resizable()
            .fontWeight(.semibold)
            .aspectRatio(contentMode: .fit)
            .frame(width: pane.glyph.width, height: pane.glyph.height)
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(pane.color.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
    }
}

struct SettingsView: View {
    // MS_SETTINGS_PANE picks the first pane (selftest screenshots).
    @State private var pane: Pane? = ProcessInfo.processInfo.environment["MS_SETTINGS_PANE"].flatMap(Pane.init) ?? .general

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label { Text(p.title) } icon: { PaneIcon(pane: p) }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 215, max: 260)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general: GeneralPane()
                case .shortcuts: ShortcutsPane()
                case .screenshots: ScreenshotsPane()
                case .recording: RecordingPane()
                case .agents: AgentsPane()
                case .about: AboutPane()
                }
            }
            .formStyle(.grouped)
            .navigationTitle((pane ?? .general).title)
        }
        .frame(minWidth: 680, minHeight: 460)
    }
}

struct GeneralPane: View {
    @AppStorage("playSound") private var sound = true
    @AppStorage("captureFolder") private var folder = ""
    @State private var login = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { login }, set: setLogin)) {
                    Text("Open at login")
                    Text("Keep MyScreen in the menu bar after you log in.")
                }
                Toggle("Capture sound", isOn: $sound)
            }
            Section {
                LabeledContent("Location") {
                    Text(URL(fileURLWithPath: MSCaptureFolder()).path(percentEncoded: false)
                        .replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .truncationMode(.middle)
                        .lineLimit(1)
                }
                HStack {
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: MSCaptureFolder())) }
                    Button("Choose…", action: choose)
                }
            } header: {
                Text("Captures folder")
            } footer: {
                Text("Recordings, and screenshots you save directly, go here.")
            }
        }
        .id(folder)
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            MSShowError("Couldn't change Open at Login", error)
        }
        login = SMAppService.mainApp.status == .enabled
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Choose"
        p.directoryURL = URL(fileURLWithPath: MSCaptureFolder())
        if p.runModal() == .OK, let u = p.url { folder = u.path }
    }
}

struct ShortcutsPane: View {
    var body: some View {
        Form {
            Section {
                row(.captureBar)
            } header: {
                Text("Capture")
            } footer: {
                Text("Click a shortcut, then press the new key combination. Delete clears it.")
            }
            Section {
                row(.shotArea); row(.shotWindow); row(.shotScreen)
            } header: {
                Text("Screenshots")
            } footer: {
                Text("Skip the capture bar and go straight to a screenshot.")
            }
            Section {
                row(.captureText)
            } header: {
                Text("Text")
            } footer: {
                Text("Select an area; the text in it is recognized and copied to the clipboard.")
            }
            Section {
                row(.recordArea); row(.recordScreen)
            } header: {
                Text("Recording")
            } footer: {
                Text("While recording, any of these stops the recording.")
            }
        }
    }

    private func row(_ a: MSAction) -> some View {
        LabeledContent(MSActionTitle(a)) { ShortcutRecorder(action: a) }
    }
}

/// Click, then press keys, like System Settings' keyboard shortcuts.
struct ShortcutRecorder: View {
    let action: MSAction
    @State private var recording = false
    @State private var label = ""
    @State private var isSet = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button { recording ? stop() : start() } label: {
                Text(recording ? "Type Shortcut" : (isSet ? label : "Record Shortcut"))
                    .foregroundStyle(recording || !isSet ? .secondary : .primary)
                    .frame(minWidth: 110)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)
            if isSet && !recording {
                Button { set(MSShortcutNone) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    .help("Clear")
            }
        }
        .onAppear(perform: refresh)
        .onDisappear(perform: stop)
        .onReceive(NotificationCenter.default.publisher(for: .MSSettingsChanged)) { _ in refresh() }
    }

    private func refresh() {
        let s = MSShortcutFor(action)
        isSet = MSShortcutIsSet(s)
        label = MSShortcutLabel(s)
    }

    private func set(_ s: MSShortcut) {
        MSSetShortcut(action, s)
        refresh()
    }

    private func start() {
        recording = true
        MSHotkeysPause()  // the current combination must reach us instead of firing
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            if e.keyCode == 53 && mods.isEmpty { stop(); return nil }                      // Esc
            if (e.keyCode == 51 || e.keyCode == 117) && mods.isEmpty { set(MSShortcutNone); stop(); return nil }
            var valid: ObjCBool = false
            let s = MSShortcutFromEvent(e, &valid)
            if !valid.boolValue { NSSound.beep(); return nil }
            set(s)
            stop()
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        MSHotkeysRegister()
    }
}

struct ScreenshotsPane: View {
    @AppStorage("afterScreenshot") private var after = 3
    @State private var reset = false

    var body: some View {
        Form {
            Section {
                Picker(selection: $after) {
                    Text("Show Preview").tag(3)
                    Text("Open in Editor").tag(0)
                    Text("Copy to Clipboard").tag(1)
                    Text("Save to Folder").tag(2)
                } label: {
                    Text("After taking a screenshot")
                    Text("Copy and Save use your default look.")
                }
            }
            Section {
                LabeledContent {
                    Button(reset ? "Done" : "Reset") { MSStyle.resetDefault(); reset = true }
                        .disabled(reset)
                } label: {
                    Text("Reset to the plain capture")
                    Text("No background, padding or shadow.")
                }
            } header: {
                Text("Default look")
            } footer: {
                Text("Style a capture in the editor, then choose Save as Default to start new captures that way.")
            }
        }
    }
}

struct RecordingPane: View {
    @AppStorage("countdown") private var countdown = 3
    @AppStorage("recordMicrophone") private var mic = false
    @AppStorage("microphoneID") private var micID = ""
    @AppStorage("recordSystemAudio") private var systemAudio = false
    @AppStorage("recordCamera") private var camera = false
    @AppStorage("cameraID") private var cameraID = ""
    @AppStorage("recordKeys") private var keys = true
    @State private var trusted = MSAccessibilityTrusted(false)

    var body: some View {
        Form {
            Section {
                Picker(selection: $countdown) {
                    Text("Off").tag(0)
                    Text("3 seconds").tag(3)
                    Text("5 seconds").tag(5)
                } label: {
                    Text("Countdown")
                    Text("Time to get ready before recording starts.")
                }
            }
            Section {
                Toggle(isOn: access($mic, .audio)) {
                    Text("Record microphone")
                    Text("Your voice, as an audio track of the recording.")
                }
                if mic { devicePicker("Microphone", .audio, $micID) }
                Toggle(isOn: $systemAudio) {
                    Text("Record system audio")
                    Text("Sound from your apps, without MyScreen's own sounds.")
                }
            } header: {
                Text("Audio")
            }
            Section {
                Toggle(isOn: access($camera, .video)) {
                    Text("Record camera")
                    Text("Records your camera too, shown as a bubble you can place in the editor.")
                }
                if camera { devicePicker("Camera", .video, $cameraID) }
            } header: {
                Text("Camera")
            }
            Section {
                Toggle(isOn: Binding(get: { keys }, set: { on in
                    keys = on
                    if on { trusted = MSAccessibilityTrusted(true) }
                })) {
                    Text("Record keystrokes")
                    Text("Shows the keys you press, and lets the camera follow your typing.")
                }
                if keys && !trusted {
                    LabeledContent {
                        Button("Open System Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    } label: {
                        Label("MyScreen doesn't have Accessibility access", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Keyboard")
            } footer: {
                Text("Keystrokes need Accessibility access, under System Settings › Privacy & Security › Accessibility. Keys typed into password fields are never recorded.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = MSAccessibilityTrusted(false)
        }
    }

    /// A toggle that asks for microphone or camera access when it's switched on.
    private func access(_ value: Binding<Bool>, _ type: AVMediaType) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { on in
            value.wrappedValue = on
            guard on else { return }
            MSRequestCaptureAccess(type) { granted in if !granted { value.wrappedValue = false } }
        })
    }

    private func devicePicker(_ title: String, _ type: AVMediaType, _ id: Binding<String>) -> some View {
        let devices = MSCaptureDevices(type)
        return Picker(title, selection: id) {
            Text("System Default").tag("")
            ForEach(devices, id: \.[0]) { d in Text(d[1]).tag(d[0]) }
            // A device that's unplugged right now keeps its place; recording falls back to the default.
            if !id.wrappedValue.isEmpty && !devices.contains(where: { $0[0] == id.wrappedValue }) {
                Text("Unavailable Device").tag(id.wrappedValue)
            }
        }
    }
}

struct AgentsPane: View {
    @AppStorage(AgentPrefs.enabledKey) private var enabled = false
    @State private var copied: String?
    @ObservedObject private var server = AgentSocketServer.shared

    private var exe: String { AgentPrefs.executablePath }
    private func quoted(_ s: String) -> String { s.contains(" ") ? "\"\(s)\"" : s }
    private var claudeCode: String { "claude mcp add myscreen -- \(quoted(exe)) --mcp" }
    private var genericJSON: String {
        Agent.json(["mcpServers": ["myscreen": ["command": exe, "args": ["--mcp"]]]])
    }
    private var opencodeJSON: String {
        Agent.json(["mcp": ["myscreen": ["type": "local", "command": [exe, "--mcp"], "enabled": true]]])
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $enabled) {
                    Text("Allow agents to edit recordings")
                    Text("AI agents (Claude Code, OpenCode, Claude Desktop, Cursor…) can read your recordings, look at frames, trim, cut, zoom, speed up and export, through MCP.")
                }
            } footer: {
                Text("Edits are saved to the recording's sidecar like your own, and can be undone. The original movie is never changed.")
            }
            if enabled {
                Section {
                    LabeledContent("Command") {
                        Text("\(quoted(exe)) --mcp")
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .truncationMode(.middle)
                            .lineLimit(1)
                    }
                    LabeledContent("Transport") { Text("stdio").foregroundStyle(.secondary) }
                    LabeledContent("Status") {
                        HStack(spacing: 6) {
                            Circle().fill(server.listening ? (server.clients > 0 ? Color.green : Color.secondary) : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(!server.listening ? "Not listening"
                                 : server.clients == 0 ? "Waiting for agents"
                                 : "\(server.clients) agent\(server.clients == 1 ? "" : "s") connected")
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text("Add MyScreen to your agent as a local (stdio) MCP server with this command. While MyScreen runs, agents edit live in its editor: you see each change on the timeline and can undo it with ⌘Z. If MyScreen isn't running, the command starts it in the background.")
                }
                Section {
                    snippet("Claude Code", "Run in Terminal", claudeCode)
                    snippet("Claude Desktop, Cursor", "Add to the mcpServers config", genericJSON)
                    snippet("OpenCode", "Add to opencode.json", opencodeJSON)
                } header: {
                    Text("Set up")
                }
            }
        }
        .onChange(of: enabled) { server.update() }
    }

    private func snippet(_ title: String, _ hint: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(copied == title ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = title
                }
            }
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(3)
                .truncationMode(.middle)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

struct AboutPane: View {
    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                    Text("MyScreen").font(.title2.weight(.semibold))
                    Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }
}

@MainActor
enum SettingsWindow {
    private static weak var window: NSWindow?

    static func show() {
        if let window { AppController.shared.bringForward(window); return }
        let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
        w.title = "Settings"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.toolbarStyle = .unified
        w.setContentSize(NSSize(width: 715, height: 500))
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.center()
        window = w
        AppController.shared.track(w)
    }
}
