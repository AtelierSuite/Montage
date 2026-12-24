import CoreMedia
import Foundation
import MontageEngine

/// Moving and trimming a clip a set way at a time, for those not dragging it.
extension ProjectEditor {
    /// Moves an edge of a clip along by a number of frames, in the
    /// timeline's trim style.
    func trimClip(_ id: Clip.ID, edge: ClipEdge, byFrames count: Int64) {
        guard let clip = project.location(of: id)?.clip, !project.isClipLocked(id) else { return }
        let from = edge == .start ? clip.timelineStart : clip.timelineRange.end
        let time = max(.zero, from + playback.frames.time(ofFrame: count))
        let style = timeline.trimStyle, syncs = timeline.syncsTracks
        perform(String(localized: "Action.TrimClip")) {
            $0.trimClip(id, edge: edge, to: time, style: style, followingLinks: true, syncingTracks: syncs)
        }
    }

    /// Moves a clip along by a number of frames, with the selection if it's
    /// part of it, and what it's linked to.
    func moveClip(_ id: Clip.ID, byFrames count: Int64) {
        moveClip(id, by: playback.frames.time(ofFrame: count))
    }

    /// Moves a clip to start at the playhead.
    func moveClipToPlayhead(_ id: Clip.ID) {
        guard let clip = project.location(of: id)?.clip else { return }
        moveClip(id, by: playback.frames.snapped(playback.currentTime) - clip.timelineStart)
    }

    private func moveClip(_ id: Clip.ID, by offset: CMTime) {
        guard !project.isClipLocked(id) else { return }
        let ids = selectedClipIDs.contains(id) ? selectedClipIDs : project.includingLinked([id])
        perform(String(localized: "Action.MoveClip")) { $0.moveClips(ids, by: offset) }
    }
}
