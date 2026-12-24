import CoreMedia
import MontageEngine
import MontageFormats
import SwiftUI

/// The captions' lane, under the timeline's ruler: a bar for each, to select,
/// move along and trim as clips are.
struct TimelineCaptionLane: View {
    @Environment(ProjectEditor.self) private var editor
    let layout: TimelineLayout
    let visible: ClosedRange<Double>
    /// The space drags are measured in.
    let space: String
    let dragActivity: GestureState<Bool>
    /// Follows a drag of a caption, or of one edge of it, from where it began.
    let onDrag: (_ caption: Caption, _ edge: ClipEdge?, _ start: CGPoint, _ location: CGPoint) -> Void
    let onDragEnd: () -> Void

    var body: some View {
        let shown = editor.project.captions.captions.map { ($0, layout.rect(of: $0)) }
            .filter { $1.maxX >= visible.lowerBound && $1.minX <= visible.upperBound }
        ForEach(shown, id: \.0.id) { caption, rect in
            bar(caption, rect: rect)
        }
        if let selected = shown.first(where: { $0.0.id == editor.timeline.selectedCaptionID }) {
            handle(selected.0, edge: .start, rect: selected.1)
            handle(selected.0, edge: .end, rect: selected.1)
        }
    }

    private func bar(_ caption: Caption, rect: CGRect) -> some View {
        let isSelected = caption.id == editor.timeline.selectedCaptionID
        let shape = RoundedRectangle(cornerRadius: 5)
        return shape
            .fill(.teal.opacity(isSelected ? 0.6 : 0.35))
            .strokeBorder(isSelected ? AnyShapeStyle(.yellow) : AnyShapeStyle(.teal), lineWidth: isSelected ? 2 : 1)
            .overlay(alignment: .leading) {
                Text(verbatim: caption.text.split(whereSeparator: \.isNewline).joined(separator: " "))
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
            }
            .clipShape(shape)
            .opacity(editor.project.captions.isHidden ? 0.4 : 1)
            .contentShape(.rect)
            .frame(width: rect.width, height: rect.height)
            .modifier(CaptionDrag(space: space, dragActivity: dragActivity) { onDrag(caption, nil, $0, $1) } onEnd: { onDragEnd() })
            .onTapGesture { editor.selectCaption(caption.id) }
            #if os(macOS)
            .contextMenu {
                Button("Inspector.Caption.Remove", systemImage: "trash", role: .destructive) { editor.removeCaptions([caption.id]) }
            }
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: caption.text))
            .accessibilityValue(Text(verbatim: spoken(caption)))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { editor.goToCaption(caption) }
            .accessibilityActions { actions(for: caption.id) }
            .offset(x: rect.minX, y: rect.minY)
    }

    private func spoken(_ caption: Caption) -> String {
        let frames = editor.playback.frames
        return String(format: String(localized: "Timeline.Accessibility.Caption"),
                      frames.spoken(caption.timelineRange.start), frames.spoken(caption.timelineRange.duration))
    }

    @ViewBuilder
    private func actions(for id: Caption.ID) -> some View {
        Button("Timeline.Accessibility.TrimStart.Later") { editor.nudgeCaption(id, edge: .start, byFrames: 1) }
        Button("Timeline.Accessibility.TrimStart.Earlier") { editor.nudgeCaption(id, edge: .start, byFrames: -1) }
        Button("Timeline.Accessibility.TrimEnd.Earlier") { editor.nudgeCaption(id, edge: .end, byFrames: -1) }
        Button("Timeline.Accessibility.TrimEnd.Later") { editor.nudgeCaption(id, edge: .end, byFrames: 1) }
        Button("Timeline.Accessibility.Move.Earlier") { editor.nudgeCaption(id, byFrames: -1) }
        Button("Timeline.Accessibility.Move.Later") { editor.nudgeCaption(id, byFrames: 1) }
        Button("Inspector.Caption.Remove") { editor.removeCaptions([id]) }
    }

    // MARK: - Trimming

    #if os(macOS)
    private let reach = (outside: 4.0, inside: 6.0)
    #else
    private let reach = (outside: 14.0, inside: 16.0)
    #endif

    private func handle(_ caption: Caption, edge: ClipEdge, rect: CGRect) -> some View {
        let inside = min(reach.inside, rect.width / 3)
        return Color.clear
            .frame(width: reach.outside + inside, height: rect.height)
            .contentShape(.rect)
            #if os(macOS)
            .pointerStyle(.frameResize(position: edge == .start ? .leading : .trailing, directions: [.inward, .outward]))
            #endif
            .overlay(alignment: edge == .start ? .trailing : .leading) {
                Capsule().fill(.yellow).frame(width: 3, height: rect.height * 0.5)
                    .padding(edge == .start ? .trailing : .leading, max(0, inside - 7))
                    .allowsHitTesting(false)
            }
            .offset(x: edge == .start ? rect.minX - reach.outside : rect.maxX - inside, y: rect.minY)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
                    .updating(dragActivity) { _, isActive, _ in isActive = true }
                    .onChanged { onDrag(caption, edge, $0.startLocation, $0.location) }
                    .onEnded { _ in onDragEnd() }
            )
            .accessibilityHidden(true)
    }
}

/// Moves a caption as clips are moved: after a long press on iOS, where a
/// plain drag scrolls, and straight away on a Mac.
private struct CaptionDrag: ViewModifier {
    let space: String
    let dragActivity: GestureState<Bool>
    let onChange: (_ start: CGPoint, _ location: CGPoint) -> Void
    let onEnd: () -> Void

    func body(content: Content) -> some View {
        #if os(macOS)
        content.gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
                .updating(dragActivity) { _, isActive, _ in isActive = true }
                .onChanged { onChange($0.startLocation, $0.location) }
                .onEnded { _ in onEnd() }
        )
        #else
        content.gesture(LongPressDragGesture(space: space, changed: onChange) { _, _ in onEnd() })
        #endif
    }
}

/// The captions' lane's header: its name, a button that hides them, and what
/// can be done with them all.
struct TimelineCaptionHeader: View {
    @Environment(ProjectEditor.self) private var editor

    var body: some View {
        let isHidden = editor.project.captions.isHidden
        HStack(spacing: 0) {
            Label("Timeline.Captions", systemImage: "captions.bubble")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Button { editor.changeCaptions { $0.isHidden = !isHidden } } label: {
                Image(systemName: isHidden ? "eye.slash" : "eye")
                    .font(.system(size: 11))
                    .foregroundStyle(isHidden ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .frame(width: 24, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(Text(isHidden ? "Timeline.Captions.Show" : "Timeline.Captions.Hide"))
            .accessibilityLabel(Text(isHidden ? "Timeline.Captions.Show" : "Timeline.Captions.Hide"))
        }
        .padding(.leading, 12)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
        .contextMenu { CaptionMenuItems() }
    }
}

/// Everything to do with the project's captions, for a menu.
struct CaptionMenuItems: View {
    @Environment(ProjectEditor.self) private var editor

    var body: some View {
        Button("Edit.AddCaption", systemImage: "plus.bubble") { editor.addCaption() }
            .disabled(!editor.canAddCaption)
        Button("Captions.Generate", systemImage: "waveform.badge.mic") { editor.timeline.captionFileRequest = .generate }
            .disabled(!editor.canExport)
        Button("Captions.Import", systemImage: "square.and.arrow.down") { editor.timeline.captionFileRequest = .read }
        if !editor.project.captions.isEmpty {
            Menu("Captions.Export", systemImage: "square.and.arrow.up") {
                ForEach(CaptionFile.allCases, id: \.self) { file in
                    Button(file.title) { editor.timeline.captionFileRequest = .write(file) }
                }
            }
            Button("Captions.RemoveAll", systemImage: "trash", role: .destructive) { editor.removeAllCaptions() }
        }
    }
}
