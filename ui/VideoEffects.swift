// The video inspector's effects: motion blur, keystrokes, and the webcam bubble.
import SwiftUI

struct VideoEffectsSections: View {
    @ObservedObject var m: EditorModel

    var body: some View {
        Section {
            Slider(value: m.bind(\.motionBlur), in: 0...1) {
                Text("Motion blur")
                Text("Softens fast zooms and pans")
            }
            Toggle(isOn: m.bind(\.showKeys)) {
                Text("Show keystrokes")
                Text("Shortcuts like ⇧⌘P; typed text stays private")
            }
        } header: {
            Text("Effects")
        }
        if m.recording?.cameraURL != nil {
            Section("Webcam") {
                Toggle("Show camera", isOn: m.bind(\.cameraBubble).animation())
                if m.style.cameraBubble {
                    LabeledContent("Position") { CornerPicker(corner: m.bind(\.cameraCorner)) }
                    Slider(value: m.bind(\.cameraSize), in: 0.1...0.35) { Text("Size") }
                }
            }
        }
    }
}

/// Four small buttons, laid out like the corners they stand for.
private struct CornerPicker: View {
    @Binding var corner: Int
    // MSStyle.cameraCorner: 0 bottom-right, 1 bottom-left, 2 top-right, 3 top-left.
    private let rows: [[(Int, String)]] = [[(3, "Top left"), (2, "Top right")], [(1, "Bottom left"), (0, "Bottom right")]]

    var body: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            ForEach(rows.indices, id: \.self) { r in
                GridRow {
                    ForEach(rows[r], id: \.0) { c, name in
                        Button { corner = c } label: { cornerIcon(c, selected: corner == c) }
                            .buttonStyle(.plain)
                            .help(name)
                            .accessibilityLabel(name)
                            .accessibilityAddTraits(corner == c ? .isSelected : [])
                    }
                }
            }
        }
    }

    /// A little screen with a dot in its corner.
    private func cornerIcon(_ c: Int, selected: Bool) -> some View {
        let left = c == 1 || c == 3, top = c == 2 || c == 3
        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.2), lineWidth: selected ? 1.5 : 0.5)
            .frame(width: 22, height: 15)
            .overlay(alignment: Alignment(horizontal: left ? .leading : .trailing, vertical: top ? .top : .bottom)) {
                Circle()
                    .fill(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 6, height: 6)
                    .padding(2.5)
            }
            .contentShape(Rectangle())
    }
}
