import CoreMedia
import Foundation
import MontageEngine
#if os(macOS)
import AppKit
#endif

/// A drag on the timeline under way: clips being moved, or a clip's edge
/// or a fade of its sound being dragged. The whole drag is one gesture on the editor, so it's one
/// undo step, and each step remakes the change from where the drag began:
/// clips a moved clip passes over come back once it's gone by.
@MainActor
struct TimelineDrag {
    enum Action {
        /// Clips moving together, taken hold of by one of them, on a track
        /// of `kind` in `row`. `range` runs from the earliest start among
        /// them to the latest end.
        case move(ids: Set<Clip.ID>, kind: Track.Kind, row: Int, range: CMTimeRange)
        /// Copies of clips being placed, leaving the clips where they were:
        /// an Option-drag on a Mac.
        case copy(ClipClipboard, newIDs: [Clip.ID: Clip.ID], kind: Track.Kind, row: Int)
        case trim(Clip.ID, ClipEdge)
        /// A clip's fade in or out being changed, where the clip's range on
        /// the timeline is `range`, and its fades began `length` long, and
        /// the other `other`.
        case fade(Clip.ID, ClipEdge, range: CMTimeRange, length: CMTime, other: CMTime)
        /// A caption being moved, or an edge of it trimmed, that began at `range`.
        case caption(Caption.ID, ClipEdge?, range: CMTimeRange)
    }

    let action: Action
    /// Where the drag began, in the lanes' space.
    let start: CGPoint
    /// The timeline as it was when the drag began.
    let layout: TimelineLayout
    let frames: FrameTime
    let snapper: TimelineSnapper
    /// Where the drag last snapped to, if it did.
    private(set) var snap: TimelineSnapper.Snap?

    #if os(macOS)
    /// How near, in points, a dragged edge has to come to a time to snap to it.
    static let snapDistance = 8.0
    #else
    static let snapDistance = 14.0
    #endif

    /// Starts moving the clip at a point, along with the rest of the
    /// selection if it's part of it, else selecting it alone. Nil if there's
    /// no clip there.
    static func move(at point: CGPoint, layout: TimelineLayout, editor: ProjectEditor) -> TimelineDrag? {
        guard let (clip, row) = layout.clip(at: point), let track = layout.rows[row].track, !track.isLocked else { return nil }
        let kind = track.kind
        if !editor.timeline.selectedClipIDs.contains(clip.id) { editor.select(clip.id) }
        let ids = editor.selectedClipIDs
        let clips = editor.project.tracks.flatMap(\.clips).filter { ids.contains($0.id) }
        let start = clips.map(\.timelineStart).min() ?? clip.timelineStart
        let end = clips.map(\.timelineRange.end).max() ?? clip.timelineRange.end
        if Self.isCopying, let clipboard = editor.project.copyClips(ids) {
            editor.beginGesture(String(localized: "Action.Duplicate"))
            let newIDs = Dictionary(uniqueKeysWithValues: clipboard.items.map { ($0.clip.id, UUID()) })
            return TimelineDrag(
                action: .copy(clipboard, newIDs: newIDs, kind: kind, row: row), start: point, layout: layout,
                frames: editor.playback.frames,
                snapper: TimelineSnapper(project: editor.project, playhead: editor.playback.currentTime, excluding: [])
            )
        }
        editor.beginGesture(String(localized: "Action.MoveClip"))
        return TimelineDrag(
            action: .move(ids: ids, kind: kind, row: row, range: CMTimeRange(start: start, end: end)),
            start: point, layout: layout, frames: editor.playback.frames,
            snapper: TimelineSnapper(project: editor.project, playhead: editor.playback.currentTime, excluding: ids)
        )
    }

    /// Whether Option is held, to drag copies rather than the clips.
    private static var isCopying: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    /// Starts trimming one edge of a clip.
    static func trim(_ id: Clip.ID, edge: ClipEdge, at point: CGPoint, layout: TimelineLayout, editor: ProjectEditor) -> TimelineDrag {
        editor.beginGesture(String(localized: "Action.TrimClip"))
        return TimelineDrag(
            action: .trim(id, edge), start: point, layout: layout, frames: editor.playback.frames,
            snapper: TimelineSnapper(
                project: editor.project, playhead: editor.playback.currentTime, excluding: editor.project.includingLinked([id])
            )
        )
    }

    /// Starts changing how long a clip's sound fades in or out.
    static func fade(_ clip: Clip, edge: ClipEdge, at point: CGPoint, layout: TimelineLayout, editor: ProjectEditor) -> TimelineDrag {
        editor.beginGesture(String(localized: "Action.ChangeFade"))
        let fades = edge == .start ? (clip.audioFadeIn, clip.audioFadeOut) : (clip.audioFadeOut, clip.audioFadeIn)
        return TimelineDrag(
            action: .fade(clip.id, edge, range: clip.timelineRange, length: fades.0, other: fades.1),
            start: point, layout: layout, frames: editor.playback.frames,
            snapper: TimelineSnapper(project: editor.project, playhead: editor.playback.currentTime, excluding: [clip.id])
        )
    }

    /// Starts moving a caption, or trimming one edge of it.
    static func caption(_ caption: Caption, edge: ClipEdge?, at point: CGPoint, layout: TimelineLayout, editor: ProjectEditor) -> TimelineDrag {
        editor.beginGesture(String(localized: edge == nil ? "Action.MoveCaption" : "Action.TrimCaption"))
        return TimelineDrag(
            action: .caption(caption.id, edge, range: caption.timelineRange), start: point, layout: layout,
            frames: editor.playback.frames, snapper: TimelineSnapper(project: editor.project, playhead: editor.playback.currentTime)
        )
    }

    private init(action: Action, start: CGPoint, layout: TimelineLayout, frames: FrameTime, snapper: TimelineSnapper) {
        self.action = action
        self.start = start
        self.layout = layout
        self.frames = frames
        self.snapper = snapper
    }

    /// Follows the drag to a point, snapping if the editor's snapping is on.
    mutating func update(to point: CGPoint, editor: ProjectEditor) {
        let tolerance = CMTime(seconds: layout.seconds(atX: Self.snapDistance), preferredTimescale: 6000)
        let isSnapping = editor.timeline.isSnapping
        switch action {
        case let .move(ids, kind, row, range):
            var offset = frames.rounded(seconds: layout.seconds(atX: point.x - start.x))
            offset = max(offset, .zero - range.start)
            snap = isSnapping ? snapper.snap(CMTimeRange(start: range.start + offset, duration: range.duration), tolerance: tolerance) : nil
            if let snap { offset = max(offset + snap.adjustment, .zero - range.start) }
            // Video tracks are shown top layer first, so up is a layer on
            // for video, and a track back for audio.
            let target = layout.rowIndex(atY: point.y)
            let trackOffset = kind == .video ? row - target : target - row
            let delta = offset
            editor.updateGesture { $0.moveClips(ids, by: delta, trackOffsets: [kind: trackOffset]) }

        case let .copy(clipboard, newIDs, kind, row):
            let range = CMTimeRange(start: clipboard.start, end: clipboard.end)
            var offset = frames.rounded(seconds: layout.seconds(atX: point.x - start.x))
            offset = max(offset, .zero - range.start)
            snap = isSnapping ? snapper.snap(CMTimeRange(start: range.start + offset, duration: range.duration), tolerance: tolerance) : nil
            if let snap { offset = max(offset + snap.adjustment, .zero - range.start) }
            let target = layout.rowIndex(atY: point.y)
            let trackOffset = kind == .video ? row - target : target - row
            let time = range.start + offset
            editor.updateGesture { $0.pasteClips(clipboard, at: time, trackOffsets: [kind: trackOffset], newIDs: newIDs) }
            editor.timeline.selectedClipIDs = Set(newIDs.values)

        case let .trim(id, edge):
            var time = max(.zero, frames.rounded(seconds: layout.seconds(atX: point.x)))
            snap = isSnapping ? snapper.snap(time, tolerance: tolerance) : nil
            if let snap { time = snap.point.time }
            let style = editor.timeline.trimStyle
            let syncs = editor.timeline.syncsTracks
            let edgeTime = time
            editor.updateGesture {
                $0.trimClip(id, edge: edge, to: edgeTime, style: style, followingLinks: true, syncingTracks: syncs)
            }

        case let .fade(id, edge, range, length, other):
            let dragged = frames.rounded(seconds: layout.seconds(atX: point.x - start.x))
            var fade = length + (edge == .start ? dragged : .zero - dragged)
            let end = edge == .start ? range.start + fade : range.end - fade
            snap = isSnapping && range.containsTime(end) ? snapper.snap(end, tolerance: tolerance) : nil
            if let snap { fade = edge == .start ? snap.point.time - range.start : range.end - snap.point.time }
            let changed = min(max(fade, .zero), range.duration - min(other, range.duration))
            editor.updateGesture { project in
                project.updateClip(id) { if edge == .start { $0.audioFadeIn = changed } else { $0.audioFadeOut = changed } }
            }

        case let .caption(id, edge, range):
            var offset = frames.rounded(seconds: layout.seconds(atX: point.x - start.x))
            var changed: CMTimeRange
            switch edge {
            case nil:
                changed = CMTimeRange(start: range.start + offset, duration: range.duration)
                snap = isSnapping ? snapper.snap(changed, tolerance: tolerance) : nil
                if let snap { offset = offset + snap.adjustment }
                changed.start = max(.zero, range.start + offset)
            case .start:
                snap = isSnapping ? snapper.snap(range.start + offset, tolerance: tolerance) : nil
                let time = max(.zero, snap?.point.time ?? range.start + offset)
                changed = CMTimeRange(start: min(time, range.end - frames.frameDuration), end: range.end)
            case .end:
                snap = isSnapping ? snapper.snap(range.end + offset, tolerance: tolerance) : nil
                let time = snap?.point.time ?? range.end + offset
                changed = CMTimeRange(start: range.start, end: max(time, range.start + frames.frameDuration))
            }
            let minimum = frames.frameDuration, final = changed
            editor.updateGesture { $0.captions.setRange(final, of: id, minimum: minimum) }
        }
    }
}
