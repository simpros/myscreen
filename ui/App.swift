// The app shell: menu bar item, the Liquid Glass capture bar, countdown and recording HUD.
import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import Vision

@_cdecl("msui_app_run")
public func msui_app_run() {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = AppController.shared
        app.run()
    }
}

// ---- Floating glass panels ----

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
func floatingPanel<V: View>(_ view: V) -> FloatingPanel {
    let host = NSHostingView(rootView: view)
    host.sizingOptions = [.intrinsicContentSize]
    let size = host.fittingSize
    let p = FloatingPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false  // Liquid Glass brings its own
    p.level = .statusBar
    p.isMovableByWindowBackground = true
    p.isReleasedWhenClosed = false
    p.hidesOnDeactivate = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    p.contentView = host
    return p
}

@MainActor
func screen(containing r: NSRect?) -> NSScreen {
    let p = r.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
    return NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main ?? NSScreen.screens[0]
}

@MainActor
func placeAtBottom(_ p: NSWindow, of s: NSScreen) {
    let v = s.visibleFrame
    p.setFrameOrigin(NSPoint(x: v.midX - p.frame.width / 2, y: v.minY + 56))
}

// ---- Views ----

struct CaptureBar: View {
    @AppStorage("mode") private var mode = 0
    let screenshot: () -> Void
    let text: () -> Void
    let record: () -> Void
    let close: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Picker("Capture", selection: $mode) {
                    Label("Entire Screen", systemImage: "display").tag(0)
                    Label("Window", systemImage: "macwindow").tag(1)
                    Label("Area", systemImage: "rectangle.dashed").tag(2)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .labelsHidden()
                .fixedSize()
                .help("What to capture")

                Button(action: screenshot) { Label("Screenshot", systemImage: "camera.viewfinder") }
                    .buttonStyle(.glass)
                    .help("Take a screenshot")
                Button(action: text) { Label("Copy Text", systemImage: "text.viewfinder") }
                    .buttonStyle(.glass)
                    .help("Select an area and copy the text in it (\(MSShortcutLabel(MSShortcutFor(.captureText))))")
                Button(action: record) { Label("Record", systemImage: "record.circle.fill") }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
                    .help("Start recording")
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
            }
            .controlSize(.large)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(24)  // room for the glass shadow
    }
}

@MainActor
final class Countdown: ObservableObject {
    @Published var n: Int
    init(_ n: Int) { self.n = n }
}

struct CountdownView: View {
    @ObservedObject var model: Countdown
    var body: some View {
        Text("\(model.n)")
            .font(.system(size: 64, weight: .semibold, design: .rounded).monospacedDigit())
            .contentTransition(.numericText(countsDown: true))
            .frame(width: 140, height: 140)
            .glassEffect(.regular, in: .circle)
            .padding(30)
    }
}

struct RecordingHUD: View {
    let elapsed: () -> TimeInterval
    let stop: () -> Void
    let stopHint: String
    let microphone: Bool
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(.red)
                .frame(width: 10, height: 10)
                .opacity(pulse ? 0.25 : 1)
                .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let s = Int(elapsed())
                Text(String(format: "%d:%02d", s / 60, s % 60))
                    .font(.system(size: 14, weight: .medium).monospacedDigit())
            }
            if microphone {
                Image(systemName: "mic.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .help("Recording the microphone")
            }
            Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
                .buttonStyle(.glass)
                .help("Stop recording (\(stopHint))")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .padding(24)
    }
}

/// The live webcam in a circle, shown while recording (MyScreen's windows are never recorded).
final class CameraBubbleView: NSView {
    init(session: AVCaptureSession, diameter: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = bounds
        layer?.addSublayer(preview)
        layer?.cornerRadius = diameter / 2
        layer?.masksToBounds = true
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.white.withAlphaComponent(0.8).cgColor
        layer?.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { nil }
}

/// Run one recognition on a tiny image so the model is loaded before it's needed.
nonisolated func warmUpTextRecognition() {
    let ctx = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    ctx?.setFillColor(gray: 1, alpha: 1)
    ctx?.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
    if let img = ctx?.makeImage() { _ = recognizeText(in: img) }
}

/// This process's physical footprint, the number Activity Monitor shows as Memory.
func footprintBytes() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? info.phys_footprint : 0
}

/// Recognized text in reading order, one line per observed line. Runs off the main thread.
nonisolated func recognizeText(in image: CGImage) -> String? {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = true
    req.automaticallyDetectsLanguage = true
    do { try VNImageRequestHandler(cgImage: image).perform([req]) } catch { return nil }
    let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

struct Toast: View {
    let message: String
    let symbol: String
    var body: some View {
        Label(message, systemImage: symbol)
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .capsule)
            .padding(24)
    }
}

/// The thumbnail that floats in the bottom-right corner after a screenshot.
struct ScreenshotPreview: View {
    let image: CGImage
    let delete: () -> Void
    let copy: () -> Void
    let edit: () -> Void
    let hover: (Bool) -> Void
    var drag: () -> Void = {}  // starts dragging the image into another app
    @State private var hovering = false
    @GestureState private var dragging = false

    private var size: CGSize {
        let maxW = 220.0, maxH = 150.0
        let w = Double(image.width), h = Double(image.height)
        let k = min(maxW / w, maxH / h)
        return CGSize(width: max(90, w * k), height: max(60, h * k))
    }

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: 12))
            .overlay {
                if hovering {
                    ZStack {
                        Color.black.opacity(0.18).clipShape(.rect(cornerRadius: 12))
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                previewButton("trash", "Delete", delete)
                                previewButton("doc.on.doc", "Copy", copy)
                                previewButton("pencil.and.outline", "Open in Editor", edit)
                            }
                        }
                    }
                    .transition(.opacity)
                }
            }
            .padding(6)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .contentShape(.rect(cornerRadius: 18))
            .onTapGesture(count: 2, perform: edit)
            .gesture(DragGesture(minimumDistance: 4).updating($dragging) { _, started, _ in
                guard !started else { return }
                started = true
                MainActor.assumeIsolated { drag() }
            })
            .onHover { h in
                withAnimation(.easeOut(duration: 0.15)) { hovering = h }
                hover(h)
            }
            .padding(20)  // room for the glass shadow and the margin to the screen edge
    }

    private func previewButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).frame(width: 20, height: 20)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .help(help)
    }
}

// ---- The controller ----

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    static let shared = AppController()

    private var status: NSStatusItem!
    private var bar: FloatingPanel?
    private var hud: FloatingPanel?
    private var cameraBubble: NSPanel?
    private var countdownPanel: FloatingPanel?
    private var recorder: MSRecorder?
    private var windows: [NSWindow] = []  // editors and Settings: the app shows in the Dock while any is open

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        AgentSocketServer.shared.update()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setStatusRecording(false)
        MSHotkeysInstall { [weak self] action in
            MainActor.assumeIsolated { self?.hotkey(action) }
        }
        NotificationCenter.default.addObserver(forName: .MSSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                MSHotkeysRegister()
                if self?.recorder?.recording != true { self?.setStatusRecording(false) }
            }
        }
        // A relaunch to shed memory (relaunchIfIdle) comes back as just the menu bar item.
        if ProcessInfo.processInfo.environment[backgroundKey] == nil { showBar() }
        unsetenv(backgroundKey)
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.relaunchIfIdle() }
        }
    }

    // ---- Staying small in the background ----
    //
    // AppKit, SwiftUI, Core Image, AVFoundation and Vision keep caches, models and render buffers
    // long after their windows close, so a used process idles at 50–100 MB against ~11 MB fresh.
    // Rather than chase every cache, once nothing has been on screen for a while the process
    // replaces itself (exec: same pid, same permissions) with a fresh copy that shows nothing.

    private let backgroundKey = "MYSCREEN_BACKGROUND"
    /// Work that runs without a visible window (OCR, a movie export after its editor closed).
    var busy = 0
    private var idleSince: Date?

    private var isIdle: Bool {
        busy == 0 && recorder == nil && windows.isEmpty && AgentSocketServer.shared.clients == 0
            && !NSApp.windows.contains { $0.isVisible && !(NSStringFromClass(type(of: $0)).contains("StatusBar")) }
    }

    private func relaunchIfIdle() {
        guard isIdle else { idleSince = nil; return }
        let since = idleSince ?? Date()
        idleSince = since
        guard Date().timeIntervalSince(since) >= 30, footprintBytes() > 16 << 20 else { return }
        guard let exe = Bundle.main.executablePath else { return }
        UserDefaults.standard.synchronize()
        setenv(backgroundKey, "1", 1)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETEXEC | POSIX_SPAWN_CLOEXEC_DEFAULT))
        let argv = CommandLine.arguments.map { strdup($0) } + [nil]
        // Only returns on failure; then carry on as we are.
        posix_spawn(nil, exe, nil, &attr, argv, environ)
        posix_spawnattr_destroy(&attr)
        unsetenv(backgroundKey)
        idleSince = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showBar() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls { if let rec = MSRecording.loadMovie(u) { openRecordingEditor(rec) } }
    }

    // ---- Windows that make MyScreen a regular app ----

    func track(_ window: NSWindow) {
        windows.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                self?.windows.removeAll { $0 === n.object as? NSWindow }
                self?.updatePolicy()
            }
        }
        updatePolicy()
        bringForward(window)
    }

    /// Make `window` key in an active app. Without this the window draws inactive: switches that
    /// are on show gray, not the accent color. Opened from the menu bar or a hotkey, another app is
    /// frontmost and won't yield to the cooperative `activate()`, and right after an accessory →
    /// regular policy switch activation only sticks on the next run loop turn.
    func bringForward(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func updatePolicy() {
        let want: NSApplication.ActivationPolicy = windows.isEmpty ? .accessory : .regular
        if NSApp.activationPolicy() != want { NSApp.setActivationPolicy(want) }
    }

    // ---- Menus ----

    private func item(_ title: String, _ action: Selector, _ key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target ?? self
        return i
    }

    private func buildMainMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "About MyScreen", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", #selector(showSettings), ","))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide MyScreen", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit MyScreen", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu

        let file = NSMenu(title: "File")
        file.addItem(item("New Capture", #selector(showBar), "n"))
        file.addItem(item("Open Recording…", #selector(openRecording), "o"))
        file.addItem(.separator())
        file.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        main.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file

        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        edit.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: ""))
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit

        let win = NSMenu(title: "Window")
        win.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        win.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = win
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }

    private func setStatusRecording(_ recording: Bool) {
        guard let b = status.button else { return }
        if recording {
            b.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
            b.contentTintColor = .systemRed
            status.menu = nil
            b.target = self
            b.action = #selector(stopRecording)
            return
        }
        b.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "MyScreen")
        b.contentTintColor = nil
        let m = NSMenu()
        var flags = NSEvent.ModifierFlags()
        let key = MSShortcutMenuKey(MSShortcutFor(.captureBar), &flags)
        let cap = item("New Capture", #selector(showBar), key)
        cap.keyEquivalentModifierMask = flags
        m.addItem(cap)
        var tflags = NSEvent.ModifierFlags()
        let tkey = MSShortcutMenuKey(MSShortcutFor(.captureText), &tflags)
        let txt = item("Copy Text from Area", #selector(captureText), tkey)
        txt.keyEquivalentModifierMask = tflags
        m.addItem(txt)
        m.addItem(item("Open Recording…", #selector(openRecording)))
        m.addItem(item("Show Captures Folder", #selector(showFolder)))
        m.addItem(.separator())
        m.addItem(item("Settings…", #selector(showSettings), ","))
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit MyScreen", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        status.menu = m
    }

    @objc func showSettings() { SettingsWindow.show() }

    @objc private func showFolder() { NSWorkspace.shared.open(URL(fileURLWithPath: MSCaptureFolder())) }

    @objc private func openRecording() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.movie]
        p.directoryURL = URL(fileURLWithPath: MSCaptureFolder())
        NSApp.activate()
        if p.runModal() == .OK, let u = p.url, let rec = MSRecording.loadMovie(u) { openRecordingEditor(rec) }
    }

    // ---- Hotkeys ----

    private func hotkey(_ action: MSAction) {
        if recorder?.recording == true {
            if action == .captureBar || action == .recordArea || action == .recordScreen { stopRecording() }
            return
        }
        switch action {
        case .captureBar: if bar?.isVisible == true { hideBar() } else { showBar() }
        case .shotArea: screenshot(of: .area)
        case .shotWindow: screenshot(of: .window)
        case .shotScreen: screenshot(of: .display)
        case .recordArea: record(of: .area)
        case .recordScreen: record(of: .display)
        case .captureText: captureText()
        @unknown default: break
        }
    }

    // ---- Capture bar ----

    private var mode: MSTargetKind { MSTargetKind(rawValue: UserDefaults.standard.integer(forKey: "mode")) ?? .display }

    @objc func showBar() {
        if recorder?.recording == true { return }
        if bar == nil {
            bar = floatingPanel(CaptureBar(screenshot: { [weak self] in self?.screenshot(of: self?.mode ?? .display) },
                                           text: { [weak self] in self?.captureText() },
                                           record: { [weak self] in self?.record(of: self?.mode ?? .display) },
                                           close: { [weak self] in self?.hideBar() }))
        }
        guard let bar else { return }
        placeAtBottom(bar, of: screen(containing: nil))
        bar.alphaValue = 0
        bar.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; bar.animator().alphaValue = 1 }
    }

    func hideBar() {
        guard let bar, bar.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; bar.animator().alphaValue = 0 },
                                             completionHandler: { bar.orderOut(nil) })
    }

    private func screenshot(of kind: MSTargetKind) {
        bar?.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            MSPickTarget(kind) { [weak self] t in
                guard let self else { return }
                guard let t else { self.showBar(); return }
                MSTakeScreenshot(t) { image, error in
                    guard let image else { MSShowError("Couldn't take the screenshot", error); return }
                    if MSPrefPlaySound() { (NSSound(named: "Grab") ?? NSSound(named: "Tink"))?.play() }
                    self.deliver(image, scale: t.scale)
                }
            }
        }
    }

    private func deliver(_ image: CGImage, scale: Double) {
        MSRefreshWallpaper()  // in case the look uses the desktop picture
        switch MSPrefAfterScreenshot() {
        case .preview:
            showPreview(image, scale: scale)
        case .openEditor:
            EditorWindow.open(EditorModel(image: image, pixelScale: scale))
        case .copy:
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(MSStyledPNG(image, scale, MSStyle.savedDefault()), forType: .png)
        default:
            let url = URL(fileURLWithPath: MSCaptureFolder()).appendingPathComponent(MSScreenshotName() + ".png")
            do { try MSStyledPNG(image, scale, MSStyle.savedDefault()).write(to: url, options: .atomic) }
            catch { MSShowError("Couldn't save the screenshot", error) }
        }
    }

    // ---- Copy text (OCR) ----

    @objc private func captureText() {
        if recorder?.recording == true { return }
        bar?.orderOut(nil)
        // Vision loads its text model lazily, which can take seconds; start while the area is being picked.
        busy += 1
        Task.detached(priority: .userInitiated) {
            warmUpTextRecognition()
            await MainActor.run { self.busy -= 1 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            MSPickTarget(.area) { [weak self] t in
                guard let self, let t else { return }
                MSTakeScreenshot(t) { image, error in
                    guard let image else { MSShowError("Couldn't capture the area", error); return }
                    let rect = t.globalRect
                    self.busy += 1
                    Task.detached(priority: .userInitiated) {
                        let text = recognizeText(in: image)
                        await MainActor.run { self.busy -= 1; self.finishText(text, near: rect) }
                    }
                }
            }
        }
    }

    private func finishText(_ text: String?, near rect: NSRect) {
        guard let text, !text.isEmpty else {
            showToast("No text found", symbol: "text.magnifyingglass", near: rect)
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        let lines = text.split(separator: "\n").count
        showToast(lines == 1 ? "Copied text" : "Copied \(lines) lines", symbol: "checkmark.circle.fill", near: rect)
    }

    private var toast: FloatingPanel?

    private func showToast(_ message: String, symbol: String, near rect: NSRect) {
        toast?.orderOut(nil)
        let p = floatingPanel(Toast(message: message, symbol: symbol))
        p.ignoresMouseEvents = true
        placeAtBottom(p, of: screen(containing: rect))
        p.alphaValue = 0
        p.orderFrontRegardless()
        toast = p
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; p.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 },
                                                 completionHandler: { p.orderOut(nil) })
            if self?.toast === p { self?.toast = nil }
        }
    }

    // ---- Preview thumbnail ----

    private var preview: FloatingPanel?
    private var previewTimer: Timer?

    private func showPreview(_ image: CGImage, scale: Double) {
        dismissPreview(animated: false)
        let view = ScreenshotPreview(
            image: image,
            delete: { [weak self] in self?.dismissPreview() },
            copy: { [weak self] in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setData(MSStyledPNG(image, scale, MSStyle.savedDefault()), forType: .png)
                self?.dismissPreview()
            },
            edit: { [weak self] in
                self?.dismissPreview(animated: false)
                EditorWindow.open(EditorModel(image: image, pixelScale: scale))
            },
            hover: { [weak self] inside in
                if inside { self?.previewTimer?.invalidate() } else { self?.schedulePreviewDismiss() }
            },
            drag: { [weak self] in
                guard let p = self?.preview, let v = p.contentView, let e = NSApp.currentEvent else { return }
                self?.previewTimer?.invalidate()
                p.alphaValue = 0.5
                ImageDrag.shared.begin(from: v, event: e, name: MSScreenshotName(), thumbnail: image,
                                       png: { MSStyledPNG(image, scale, MSStyle.savedDefault()) },
                                       ended: { [weak self] in self?.dismissPreview(animated: false) })
            })
        let p = floatingPanel(view)
        p.isMovableByWindowBackground = false
        let v = screen(containing: nil).visibleFrame
        let end = NSPoint(x: v.maxX - p.frame.width, y: v.minY)
        p.setFrameOrigin(NSPoint(x: end.x + 40, y: end.y))
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrameOrigin(end)
            p.animator().alphaValue = 1
        }
        preview = p
        schedulePreviewDismiss()
    }

    private func schedulePreviewDismiss() {
        previewTimer?.invalidate()
        previewTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissPreview() }
        }
    }

    private func dismissPreview(animated: Bool = true) {
        previewTimer?.invalidate()
        previewTimer = nil
        guard let p = preview else { return }
        preview = nil
        guard animated else { p.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().setFrameOrigin(NSPoint(x: p.frame.minX + 40, y: p.frame.minY))
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }

    private func record(of kind: MSTargetKind) {
        bar?.orderOut(nil)
        MSPickTarget(kind) { [weak self] t in
            guard let self else { return }
            guard let t else { self.showBar(); return }
            self.countdown(on: t) { self.startRecording(t) }
        }
    }

    // ---- Countdown and recording ----

    private func countdown(on t: MSTarget, then go: @escaping () -> Void) {
        let secs = MSPrefCountdown()
        guard secs > 0 else { go(); return }
        let model = Countdown(secs)
        let p = floatingPanel(CountdownView(model: model))
        p.ignoresMouseEvents = true
        p.sharingType = .none
        let f = screen(containing: t.globalRect).frame
        p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.midY - p.frame.height / 2))
        p.orderFrontRegardless()
        countdownPanel = p
        Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                if model.n > 1 {
                    withAnimation(.snappy) { model.n -= 1 }
                    return
                }
                timer.invalidate()
                self?.countdownPanel?.orderOut(nil)
                self?.countdownPanel = nil
                go()
            }
        }
    }

    private func startRecording(_ t: MSTarget) {
        let r = MSRecorder()
        recorder = r
        r.start(with: t, started: { [weak self] error in
            guard let self else { return }
            if let error {
                self.recorder = nil
                MSShowError("Couldn't start recording", error)
                self.showBar()
                return
            }
            self.setStatusRecording(true)
            self.showHud(t)
        }, finished: { [weak self] rec, error in
            guard let self else { return }
            self.hideHud()
            self.setStatusRecording(false)
            self.recorder = nil
            guard let rec else { MSShowError("The recording failed", error); return }
            self.openRecordingEditor(rec)
        })
    }

    @objc private func stopRecording() {
        guard recorder?.recording == true else { return }
        recorder?.stop()
        hideHud()
    }

    /// Room around the HUD's glass for its shadow (RecordingHUD's outer padding).
    private let hudInset: CGFloat = 24

    private func showHud(_ t: MSTarget) {
        let hint = MSShortcutLabel(MSShortcutFor(.captureBar))
        let p = floatingPanel(RecordingHUD(elapsed: { [weak self] in self?.recorder?.elapsed ?? 0 },
                                           stop: { [weak self] in self?.stopRecording() }, stopHint: hint,
                                           microphone: recorder?.microphone == true))
        p.sharingType = .none  // belt and braces: the capture filter already leaves MyScreen out
        // Bottom-right of the recorded screen, 20 pt from the edges of the glass.
        let v = screen(containing: t.globalRect).visibleFrame
        p.setFrameOrigin(NSPoint(x: v.maxX - p.frame.width + hudInset - 20, y: v.minY - hudInset + 20))
        p.orderFrontRegardless()
        hud = p
        if let session = recorder?.cameraSession { showCameraBubble(session, above: p) }
    }

    private func showCameraBubble(_ session: AVCaptureSession, above hud: NSWindow) {
        let d: CGFloat = 150
        let b = NSPanel(contentRect: NSRect(x: 0, y: 0, width: d, height: d),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        b.isOpaque = false
        b.backgroundColor = .clear
        b.hasShadow = true
        b.level = .statusBar
        b.isMovableByWindowBackground = true
        b.isReleasedWhenClosed = false
        b.hidesOnDeactivate = false
        b.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        b.sharingType = .none
        b.contentView = CameraBubbleView(session: session, diameter: d)
        let glass = hud.frame.insetBy(dx: hudInset, dy: hudInset)
        b.setFrameOrigin(NSPoint(x: glass.maxX - d, y: glass.maxY + 12))
        b.orderFrontRegardless()
        cameraBubble = b
    }

    private func hideHud() {
        hud?.orderOut(nil)
        hud = nil
        cameraBubble?.orderOut(nil)
        cameraBubble?.contentView = nil  // let go of the capture session
        cameraBubble = nil
    }

    func openRecordingEditor(_ rec: MSRecording) {
        MSOpenRecordingAsset(rec) { asset, track, error in
            guard let asset, let track else { MSShowError("Couldn't open the recording", error); return }
            EditorWindow.open(EditorModel(recording: rec, asset: asset, track: track))
        }
    }
}
