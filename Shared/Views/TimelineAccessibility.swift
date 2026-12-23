import CoreMedia
import MontageEngine
import SwiftUI

/// The clips, transitions and markers drawn on the timeline's canvas, as
/// elements for VoiceOver and Voice Control, each where it's drawn. Dragging
/// isn't needed for anything here: what a drag does comes as actions.
struct TimelineAccessibilityElements: View {
    @Environment(ProjectEditor.self) private var editor
    let layout: TimelineLayout
    /// The part of the lanes the canvas covers.
    let visible: ClosedRange<Double>
    let media: [MediaItem.ID: MediaItem]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(editor.project.markers.filter { visible.contains(layout.x($0.time)) }) { marker in
                element(marker, at: CGRect(x: layout.x(marker.time) - 12, y: 0, width: 24, height: TimelineLayout.rulerHeight))
            }
            ForEach(layout.clips(in: visible), id: \.clip.id) { clip, row in
                if let track = layout.rows[row].track {
                    element(clip, on: track, at: layout.rect(of: clip, inRow: row))
                }
            }
            ForEach(Array(layout.rows.enumerated()), id: \.element.id) { index, row in
                ForEach(row.transitions, id: \.id) { transition in
                    let rect = layout.rect(of: transition, inRow: index)
                    if rect.maxX >= visible.lowerBound, rect.minX <= visible.upperBound { element(transition, at: rect) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func area(_ rect: CGRect) -> some View {
        let start = max(rect.minX, visible.lowerBound)
        let end = max(min(rect.maxX, visible.upperBound), start + 1)
        return Color.clear
            .frame(width: end - start, height: rect.height)
            .accessibilityElement()
            .offset(x: start - visible.lowerBound, y: rect.minY)
    }

    // MARK: - Clips

    private func element(_ clip: Clip, on track: Track, at rect: CGRect) -> some View {
        let name = clip.title(media: media)
        let frames = editor.playback.frames
        let isLocked = track.isLocked
        var value = String(format: String(localized: "Timeline.Accessibility.Clip"), trackName(track),
                           frames.spoken(clip.timelineStart), frames.spoken(clip.duration))
        if isLocked { value += ", " + String(localized: "Timeline.Accessibility.Locked") }
        return area(rect)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityValue(Text(verbatim: value))
            .accessibilityAddTraits(editor.timeline.selectedClipIDs.contains(clip.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { editor.select(clip.id, extending: editor.timeline.selectsMultiple) }
            .accessibilityActions { if !isLocked { actions(for: clip) } }
    }

    @ViewBuilder
    private func actions(for clip: Clip) -> some View {
        ForEach(editor.clipMenuActions(for: clip.id).joined().filter { $0.isEnabled && [.split, .delete].contains($0.id) }) { action in
            Button(action.title, action: action.perform)
        }
        Button("Timeline.Accessibility.TrimStart.Later") { trim(clip.id, .start, by: 1) }
        Button("Timeline.Accessibility.TrimStart.Earlier") { trim(clip.id, .start, by: -1) }
        Button("Timeline.Accessibility.TrimEnd.Earlier") { trim(clip.id, .end, by: -1) }
        Button("Timeline.Accessibility.TrimEnd.Later") { trim(clip.id, .end, by: 1) }
        Button("Timeline.Accessibility.Move.Earlier") { move(clip.id) { $0.moveClip(clip.id, byFrames: -1) } }
        Button("Timeline.Accessibility.Move.Later") { move(clip.id) { $0.moveClip(clip.id, byFrames: 1) } }
        Button("Timeline.Accessibility.Move.Playhead") { move(clip.id) { $0.moveClipToPlayhead(clip.id) } }
    }

    private func trim(_ id: Clip.ID, _ edge: ClipEdge, by count: Int64) {
        editor.trimClip(id, edge: edge, byFrames: count)
        guard let clip = editor.project.location(of: id)?.clip else { return }
        announce(editor.playback.frames.spoken(clip.duration))
    }

    private func move(_ id: Clip.ID, _ change: (ProjectEditor) -> Void) {
        change(editor)
        guard let clip = editor.project.location(of: id)?.clip else { return }
        announce(editor.playback.frames.spoken(clip.timelineStart))
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }

    /// The track's name, or its kind and number, counted from the main
    /// track out.
    private func trackName(_ track: Track) -> String {
        if let name = track.name { return name }
        let number = (editor.project.tracks.filter { $0.kind == track.kind }.firstIndex { $0.id == track.id } ?? 0) + 1
        let kind = track.kind == .video ? String(localized: "Timeline.Track.Video") : String(localized: "Timeline.Track.Audio")
        return "\(kind) \(number)"
    }

    // MARK: - Transitions and markers

    private func element(_ transition: PlacedTransition, at rect: CGRect) -> some View {
        let frames = editor.playback.frames
        let range = transition.timelineRange
        let value = String(format: String(localized: "Timeline.Accessibility.Transition"), frames.spoken(range.start), frames.spoken(range.duration))
        return area(rect)
            .accessibilityLabel(Text(verbatim: transition.kind.title))
            .accessibilityValue(Text(verbatim: value))
            .accessibilityAddTraits(editor.timeline.selectedTransitionID == transition.id ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { editor.selectTransition(transition.id) }
            .accessibilityAction(named: Text("Inspector.Transition.Remove")) {
                editor.selectTransition(transition.id)
                editor.removeSelectedTransition()
            }
    }

    private func element(_ marker: Marker, at rect: CGRect) -> some View {
        area(rect)
            .accessibilityLabel(marker.name.isEmpty ? Text("Inspector.Marker.Title") : Text(verbatim: marker.name))
            .accessibilityValue(Text(verbatim: editor.playback.frames.spoken(marker.time)))
            .accessibilityAddTraits(editor.timeline.selectedMarkerID == marker.id ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { editor.goToMarker(marker) }
            .accessibilityAction(named: Text("Inspector.Marker.Remove")) { editor.removeMarkers([marker.id]) }
    }
}

/// The ruler as something to adjust: a frame at a time, with further steps
/// as actions. A view of its own, as what it says changes every frame while
/// playing.
struct TimelineRulerElement: View {
    @Environment(ProjectEditor.self) private var editor

    var body: some View {
        let playback = editor.playback
        Color.clear
            .accessibilityElement()
            .accessibilityLabel(Text("Timeline.Accessibility.Playhead"))
            .accessibilityValue(Text(verbatim: playback.frames.spoken(playback.currentTime)))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: playback.step(by: 1)
                case .decrement: playback.step(by: -1)
                @unknown default: break
                }
            }
            .accessibilityActions {
                Button("Timeline.Accessibility.Forward.Second") { playback.step(by: playback.frames.timecodeRate) }
                Button("Timeline.Accessibility.Back.Second") { playback.step(by: -playback.frames.timecodeRate) }
                Button("Timeline.Accessibility.Forward.TenSeconds") { playback.step(by: playback.frames.timecodeRate * 10) }
                Button("Timeline.Accessibility.Back.TenSeconds") { playback.step(by: -playback.frames.timecodeRate * 10) }
                if editor.nextMarker != nil { Button("Marker.Next") { editor.goToNextMarker() } }
                if editor.previousMarker != nil { Button("Marker.Previous") { editor.goToPreviousMarker() } }
            }
    }
}

extension FrameTime {
    /// A time to be read out: hours, minutes and seconds, then frames.
    func spoken(_ time: CMTime) -> String {
        let frame = frame(at: time)
        let whole = Duration.seconds(frame / timecodeRate).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        return String(format: String(localized: "Timeline.Accessibility.Time"), whole, Int(frame % timecodeRate))
    }
}

extension Clip {
    /// What the clip is called on the timeline: its media's name, or its
    /// words, or the name of its shape.
    func title(media: [MediaItem.ID: MediaItem]) -> String {
        switch content {
        case .media(let id), .image(let id): media[id]?.name ?? ""
        case .text(let text): text.string.split(whereSeparator: \.isNewline).joined(separator: " ")
        case .shape(let shape): shape.kind.title
        }
    }
}
