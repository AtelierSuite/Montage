import CoreMedia
import MontageEngine
import SwiftUI

/// The selected caption's words and times, how all the captions look, and
/// every caption in the project to go to.
struct CaptionInspector: View {
    @Environment(ProjectEditor.self) private var editor
    let caption: Caption

    var body: some View {
        Form {
            Section("Inspector.Caption.Title") {
                TextField("Inspector.Caption.Text", text: Binding {
                    caption.text
                } set: { editor.setCaptionText($0, of: caption.id) }, axis: .vertical)
                    .lineLimit(2...6)
                    .id(caption.id)
                time("Inspector.Caption.Start", caption.timelineRange.start, edge: .start)
                time("Inspector.Caption.End", caption.timelineRange.end, edge: .end)
                Button("Inspector.Caption.Remove", systemImage: "trash", role: .destructive) { editor.removeCaptions([caption.id]) }
            }
            CaptionStyleSection()
            CaptionList()
        }
        .formStyle(.grouped)
    }

    private func time(_ title: LocalizedStringKey, _ time: CMTime, edge: ClipEdge) -> some View {
        LabeledContent(title) {
            HStack {
                Text(verbatim: editor.playback.frames.timecode(time)).monospacedDigit()
                Stepper(title) {
                    editor.nudgeCaption(caption.id, edge: edge, byFrames: 1)
                } onDecrement: {
                    editor.nudgeCaption(caption.id, edge: edge, byFrames: -1)
                }
                .labelsHidden()
                .accessibilityValue(Text(verbatim: editor.playback.frames.spoken(time)))
            }
        }
    }
}

/// How every caption looks, and where in the frame they go.
private struct CaptionStyleSection: View {
    @Environment(ProjectEditor.self) private var editor

    private static let families = FontResolver.families

    var body: some View {
        let style = editor.project.captions.style
        Section {
            Picker("Inspector.Text.Font", selection: binding(\.style.fontFamily)) {
                ForEach(Self.families.contains(style.fontFamily) ? Self.families : [style.fontFamily] + Self.families, id: \.self) {
                    Text(verbatim: $0).tag($0)
                }
            }
            Picker("Inspector.Text.Weight", selection: binding(\.style.weight)) {
                ForEach(FontWeight.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            Toggle("Inspector.Text.Italic", isOn: binding(\.style.isItalic))
            CaptionSlider(title: "Inspector.Text.Size", value: \.style.fontSize.value, range: 8...200, format: ParameterFormat.whole)
            CaptionColor(title: "Inspector.Fill.Color", color: \.style.fill.color.value)
            CaptionSlider(title: "Inspector.Caption.Height", value: \.height, range: 0...1, format: ParameterFormat.percent)
            Toggle("Inspector.Text.Background", isOn: binding(\.style.background.isEnabled))
            if style.background.isEnabled {
                CaptionColor(title: "Inspector.Text.Background.Color", color: \.style.background.color.value)
            }
            Toggle("Inspector.Text.Outline", isOn: binding(\.style.outline.isEnabled))
            if style.outline.isEnabled {
                CaptionColor(title: "Inspector.Stroke.Color", color: \.style.outline.color.value)
                CaptionSlider(title: "Inspector.Stroke.Width", value: \.style.outline.width.value, range: 0...30, format: ParameterFormat.whole)
            }
            Toggle("Inspector.Shadow", isOn: binding(\.style.shadow.isEnabled))
            Button("Inspector.Caption.ResetLook") {
                editor.changeCaptions {
                    $0.style = CaptionTrack.defaultStyle
                    $0.position = CaptionTrack.defaultPosition
                }
            }
            .disabled(style == CaptionTrack.defaultStyle && editor.project.captions.position == CaptionTrack.defaultPosition)
        } header: {
            Text("Inspector.Caption.Look")
        } footer: {
            Text("Inspector.Caption.Look.Footer")
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<CaptionTrack, Value>) -> Binding<Value> {
        let editor = editor
        return Binding { editor.project.captions[keyPath: keyPath] } set: { value in
            editor.changeCaptions { $0[keyPath: keyPath] = value }
        }
    }
}

extension CaptionTrack {
    /// How far up the frame the captions are, from the bottom.
    fileprivate var height: Double {
        get { 1 - position.y }
        set { position.y = 1 - newValue }
    }
}

private struct CaptionSlider: View {
    @Environment(ProjectEditor.self) private var editor
    let title: LocalizedStringKey
    let value: WritableKeyPath<CaptionTrack, Double>
    let range: ClosedRange<Double>
    let format: (Double) -> String

    /// Whether the slider's being dragged, so each move isn't an undo step.
    @State private var isDragging = false

    var body: some View {
        let current = editor.project.captions[keyPath: value]
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) { Text(verbatim: format(current)).monospacedDigit() }
            Slider(value: Binding { min(max(current, range.lowerBound), range.upperBound) } set: { new in
                editor.changeCaptions(continuously: isDragging) { $0[keyPath: value] = new }
            }, in: range) { dragging in
                isDragging = dragging
                if !dragging { editor.endGesture() }
            }
            .labelsHidden()
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: format(current)))
            .onDisappear { if isDragging { editor.endGesture() } }
        }
    }
}

private struct CaptionColor: View {
    @Environment(ProjectEditor.self) private var editor
    let title: LocalizedStringKey
    let color: WritableKeyPath<CaptionTrack, RGBAColor>

    /// Whose changes join one undo step: this well's.
    @State private var coalescingKey = UUID()

    var body: some View {
        ColorPicker(title, selection: Binding { editor.project.captions[keyPath: color].cgColor } set: { new in
            guard let new = RGBAColor(new) else { return }
            editor.coalescingChanges(coalescingKey) { editor.changeCaptions { $0[keyPath: color] = new } }
        })
    }
}

/// Every caption, in time order: tap to go to one.
private struct CaptionList: View {
    @Environment(ProjectEditor.self) private var editor

    var body: some View {
        Section("Timeline.Captions") {
            ForEach(editor.project.captions.captions) { caption in
                Button { editor.goToCaption(caption) } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: caption.text)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: editor.playback.frames.timecode(caption.timelineRange.start))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(caption.id == editor.timeline.selectedCaptionID ? Color.accentColor.opacity(0.15) : nil)
                .contextMenu {
                    Button("Inspector.Caption.Remove", systemImage: "trash", role: .destructive) { editor.removeCaptions([caption.id]) }
                }
            }
        }
    }
}
