import CoreMedia
import Foundation

/// Changes to the project's media and the clips made from it.
extension Project {
    /// How long a still image's clip lasts when it's added to the timeline.
    public static let defaultImageDuration = CMTime(value: 5, timescale: 1)

    /// The kind of track a media item's clips go on.
    public static func trackKind(for kind: MediaItem.Kind) -> Track.Kind {
        kind == .audio ? .audio : .video
    }

    /// Adds media to the end of the library.
    public mutating func addMedia(_ items: [MediaItem]) {
        media.append(contentsOf: items)
    }

    /// Takes media out of the library, and every clip made from it off the
    /// timeline. Tracks left empty stay.
    public mutating func removeMedia(_ ids: Set<MediaItem.ID>) {
        media.removeAll { ids.contains($0.id) }
        for index in tracks.indices {
            for clip in tracks[index].clips where clip.mediaID.map(ids.contains) == true {
                tracks[index].remove(clip.id)
            }
        }
    }

    /// Puts the whole of a media item at the end of the first track of its
    /// kind: video and images on the first video track, audio on the first
    /// audio track. The track is made if there isn't one. Returns the new
    /// clip's ID, or nil if the item isn't in the project.
    @discardableResult
    public mutating func appendClip(of mediaID: MediaItem.ID) -> Clip.ID? {
        guard let item = mediaItem(id: mediaID) else { return nil }
        guard let duration = newClipDuration(of: item) else { return nil }
        let index = firstTrackIndex(of: Self.trackKind(for: item.kind))
        let clip = Clip(
            content: item.content, sourceRange: CMTimeRange(start: .zero, duration: duration),
            timelineStart: frames.ceiling(tracks[index].end)
        )
        tracks[index].insert(clip)
        return clip.id
    }

    /// Changes a clip in place, on whichever track holds it.
    public mutating func updateClip(_ id: Clip.ID, _ change: (inout Clip) -> Void) {
        guard let index = tracks.firstIndex(where: { $0.clip(id: id) != nil }) else { return }
        tracks[index].update(id, change)
    }

    /// Names a track. A name that's blank once trimmed takes the name away,
    /// leaving the track known by its kind.
    public mutating func renameTrack(_ id: Track.ID, to name: String) {
        guard let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        tracks[index].name = trimmed.isEmpty ? nil : trimmed
    }

    /// Leaves a track's picture out of playback and export, or puts it back.
    public mutating func setTrackHidden(_ id: Track.ID, _ isHidden: Bool) {
        guard let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[index].isHidden = isHidden
    }

    /// Leaves a track's sound out of playback and export, or puts it back.
    public mutating func setTrackMuted(_ id: Track.ID, _ isMuted: Bool) {
        guard let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[index].isMuted = isMuted
    }

    /// The first track of a kind, made if there's none. Video tracks come
    /// before audio tracks, so a new video track goes after the last video
    /// track and a new audio track at the end.
    private mutating func firstTrackIndex(of kind: Track.Kind) -> Int {
        if let index = tracks.firstIndex(where: { $0.kind == kind }) { return index }
        let index = kind == .video ? (tracks.firstIndex { $0.kind == .audio } ?? tracks.endIndex) : tracks.endIndex
        tracks.insert(Track(kind: kind), at: index)
        return index
    }
}
