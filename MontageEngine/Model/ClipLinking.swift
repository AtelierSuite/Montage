import CoreMedia
import Foundation

/// Clips linked to one another, such as a video and the sound detached
/// from it, which edits keep together.
extension Project {
    /// The clips and every clip linked to any of them.
    public func includingLinked(_ ids: Set<Clip.ID>) -> Set<Clip.ID> {
        let clips = tracks.flatMap(\.clips)
        let links = Set(clips.filter { ids.contains($0.id) }.compactMap(\.linkID))
        guard !links.isEmpty else { return ids }
        return ids.union(clips.filter { $0.linkID.map(links.contains) == true }.map(\.id))
    }

    /// The other clips linked to a clip.
    public func linkedClips(of id: Clip.ID) -> [Clip] {
        guard let link = location(of: id)?.clip.linkID else { return [] }
        return tracks.flatMap(\.clips).filter { $0.linkID == link && $0.id != id }
    }

    public func areLinked(_ ids: Set<Clip.ID>) -> Bool {
        tracks.flatMap(\.clips).contains { ids.contains($0.id) && $0.linkID != nil }
    }

    /// Lets the clips be edited apart from those they're linked to.
    public mutating func unlinkClips(_ ids: Set<Clip.ID>) {
        let links = Set(tracks.flatMap(\.clips).filter { ids.contains($0.id) }.compactMap(\.linkID))
        for index in tracks.indices {
            tracks[index].updateEach { if let link = $0.linkID, links.contains(link) { $0.linkID = nil } }
        }
    }

    /// Links clips so edits keep them together: a video clip and sound of the
    /// same media, say. Needs at least two clips.
    public mutating func linkClips(_ ids: Set<Clip.ID>) {
        guard ids.count > 1 else { return }
        let link = UUID()
        for index in tracks.indices {
            tracks[index].updateEach { if ids.contains($0.id) { $0.linkID = link } }
        }
    }

    /// How far a clip has slipped from the clips it's linked to that play
    /// the same media: the time the media starts on the timeline, against
    /// theirs. Nil when it's linked to none, or is still in sync.
    public func syncOffset(of id: Clip.ID) -> CMTime? {
        guard let clip = location(of: id)?.clip, let mediaID = clip.mediaID else { return nil }
        func anchor(_ clip: Clip) -> CMTime {
            clip.timelineStart - clip.speed.timelineDuration(ofMedia: clip.isReversed ? .zero - clip.sourceRange.end : clip.sourceRange.start)
        }
        let partner = linkedClips(of: id).first { $0.mediaID == mediaID }
        guard let partner, partner.isReversed == clip.isReversed, clip.freezeTime == nil, partner.freezeTime == nil else { return nil }
        let offset = anchor(clip) - anchor(partner)
        return offset == .zero ? nil : offset
    }

    /// Trims a clip, as `trimClip` does, along with the clips linked to it
    /// whose edge is where its edge was. With `syncingTracks`, a ripple also
    /// moves every other unlocked track from the edit on, taking time out
    /// of them as the clip gets shorter, so everything stays in sync.
    @discardableResult
    public mutating func trimClip(
        _ id: Clip.ID, edge: ClipEdge, to time: CMTime, style: TrimStyle, followingLinks: Bool, syncingTracks: Bool
    ) -> CMTime? {
        guard let (trackIndex, clip) = location(of: id) else { return nil }
        let edgeTime = edge == .start ? clip.timelineStart : clip.timelineRange.end
        let partners = followingLinks ? linkedClips(of: id).filter {
            (edge == .start ? $0.timelineStart : $0.timelineRange.end) == edgeTime && !isClipLocked($0.id)
        } : []
        guard let result = trimClip(id, edge: edge, to: time, style: style) else { return nil }
        for partner in partners {
            trimClip(partner.id, edge: edge, to: result, style: style)
        }
        guard syncingTracks, style == .ripple, let trimmed = location(of: id)?.clip else { return result }
        // What follows the clip moved by as much as its end did.
        let delta = trimmed.timelineRange.end - clip.timelineRange.end
        guard delta != .zero else { return result }
        let point = clip.timelineRange.end
        let edited = Set([tracks[trackIndex].id] + partners.compactMap { location(of: $0.id).map { tracks[$0.trackIndex].id } })
        for index in tracks.indices where !edited.contains(tracks[index].id) && !tracks[index].isLocked {
            if delta < .zero { clearRange(CMTimeRange(start: point + delta, end: point), onTrackAt: index) }
            shiftClips(onTrackAt: index, from: point, by: delta)
        }
        return result
    }
}
