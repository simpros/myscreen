// Getting a finished screenshot out: encoding (PNG, JPEG, HEIC) and dragging it into other apps.
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum StillFormat: Int, CaseIterable {
    case png, jpeg, heic
    var title: String { ["PNG", "JPEG", "HEIC"][rawValue] }
    var type: UTType { [UTType.png, .jpeg, .heic][rawValue] }
    var ext: String { ["png", "jpg", "heic"][rawValue] }

    func encode(_ image: CGImage) -> Data? {
        if self == .png { return MSPNGData(image) }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

/// Starts an AppKit drag of a finished image: a file (most apps want one) plus the PNG itself.
@MainActor
final class ImageDrag: NSObject, NSDraggingSource {
    static let shared = ImageDrag()
    private var ended: (() -> Void)?

    /// `png` is produced lazily, once the drag really starts.
    func begin(from view: NSView, event: NSEvent, name: String, thumbnail: CGImage?, png: () -> Data?, ended: (() -> Void)? = nil) {
        guard let data = png() else { ended?(); return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MyScreen Drags", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".png")
        do { try data.write(to: url, options: .atomic) } catch { ended?(); return }

        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(data, forType: .png)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let p = view.convert(event.locationInWindow, from: nil)
        var size = CGSize(width: 160, height: 100)
        if let t = thumbnail {
            let k = min(180 / CGFloat(t.width), 120 / CGFloat(t.height))
            size = CGSize(width: CGFloat(t.width) * k, height: CGFloat(t.height) * k)
        }
        let frame = CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height)
        drag.setDraggingFrame(frame, contents: thumbnail.map { NSImage(cgImage: $0, size: size) })
        self.ended = ended
        view.beginDraggingSession(with: [drag], event: event, source: self)
    }

    nonisolated func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    nonisolated func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        MainActor.assumeIsolated {
            let e = ended
            ended = nil
            e?()
        }
    }
}

/// A view you can drag the image out of (the editor toolbar's handle).
struct DragOutHandle: NSViewRepresentable {
    let name: () -> String
    let thumbnail: () -> CGImage?
    let png: () -> Data?

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ v: HandleView, context: Context) { v.source = self }

    final class HandleView: NSView {
        var source: DragOutHandle?
        private var down: NSEvent?
        private let icon = NSImageView()

        override init(frame: NSRect) {
            super.init(frame: frame)
            icon.image = NSImage(systemSymbolName: "photo.badge.arrow.down", accessibilityDescription: "Drag")?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
            icon.contentTintColor = .labelColor
            icon.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            NSLayoutConstraint.activate([icon.centerXAnchor.constraint(equalTo: centerXAnchor),
                                         icon.centerYAnchor.constraint(equalTo: centerYAnchor)])
            toolTip = "Drag the image into another app"
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { NSSize(width: 32, height: 28) }
        override var mouseDownCanMoveWindow: Bool { false }  // it's in the title bar
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with e: NSEvent) { down = e }
        override func mouseDragged(with e: NSEvent) {
            guard let d = down, let s = source,
                  hypot(e.locationInWindow.x - d.locationInWindow.x, e.locationInWindow.y - d.locationInWindow.y) > 3 else { return }
            down = nil
            ImageDrag.shared.begin(from: self, event: e, name: s.name(), thumbnail: s.thumbnail(), png: s.png)
        }
    }
}
