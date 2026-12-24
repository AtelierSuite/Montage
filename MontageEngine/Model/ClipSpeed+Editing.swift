import CoreMedia
import Foundation

extension Project {
    /// Whether a clip's speed can be changed: one of media with time of its
    /// own, on a track that isn't locked.
    public func canChangeSpeed(of id: Clip.ID) -> Bool {
        guard let (trackIndex, clip) = location(of: id) else { return false }
        return !tracks[trackIndex].isLocked && !isStill(clip)
    }

    /// Plays a clip at another speed, keeping the media it plays, so it gets
    /// longer or shorter from where it starts. Its keyframes stay on the
    /// same frames of the media.
    ///
    /// Without `ripple`, a clip made longer stops at the next clip on its
    /// track, taking less of its media; with it, the clips after it move
    /// along instead. Its end stays on the frame grid, and within its media.
    /// Returns whether the clip changed.
    @discardableResult
    public mutating func setSpeed(_ speed: ClipSpeed, ofClip id: Clip.ID, ripple: Bool = false) -> Bool {
        guard canChangeSpeed(of: id), let (trackIndex, clip) = location(of: id) else { return false }
        var duration = frames.nearest(speed.timelineDuration(ofMedia: clip.sourceRange.duration))
        if let media = mediaDuration(of: clip) {
            let available = clip.isReversed ? clip.sourceRange.end : media - clip.sourceRange.start
            duration = min(duration, frames.floor(speed.timelineDuration(ofMedia: available)))
        }
        if !ripple, let after = neighbours(of: clip, onTrackAt: trackIndex).after {
            duration = min(duration, after.timelineStart - clip.timelineStart)
        }
        duration = max(duration, minimumClipDuration)
        let oldSpeed = clip.speed
        let oldEnd = clip.timelineRange.end
        tracks[trackIndex].update(id) { clip in
            clip.retimeKeyframes { speed.timelineDuration(ofMedia: oldSpeed.mediaDuration(ofTimeline: $0)) }
            clip.speed = speed
            clip.moveEnd(to: clip.timelineStart + duration)
        }
        if ripple {
            shiftClips(onTrackAt: trackIndex, from: oldEnd, by: clip.timelineStart + duration - oldEnd, except: [id])
        }
        return location(of: id)?.clip != clip
    }

    /// Plays a clip's media backwards, or forwards again, keeping the part
    /// of it that plays and its place on the timeline.
    public mutating func setReversed(_ isReversed: Bool, ofClip id: Clip.ID) {
        guard canChangeSpeed(of: id) else { return }
        updateClip(id) { $0.isReversed = isReversed }
    }

    /// Makes a clip's speed go up and down through it, or steady again,
    /// keeping its length.
    public mutating func setSpeedCurve(_ curve: SpeedCurve?, ofClip id: Clip.ID) {
        guard canChangeSpeed(of: id) else { return }
        updateClip(id) { $0.speedCurve = curve }
    }

    /// Whether a freeze frame can be added to a clip at a time: a video's
    /// picture, somewhere inside it, on a track that isn't locked.
    public func canFreezeFrame(ofClip id: Clip.ID, at time: CMTime) -> Bool {
        guard canChangeSpeed(of: id), let (trackIndex, clip) = location(of: id) else { return false }
        return tracks[trackIndex].kind == .video && mediaItem(id: clip.mediaID)?.kind == .video
            && time >= clip.timelineStart && time < clip.timelineRange.end
    }

    /// Holds the frame of a clip at a time for `duration`: the clip is cut
    /// there and what follows on its track moves along to make room, and so
    /// does what follows on the tracks of the clips linked to it. With
    /// `syncingTracks`, every other unlocked track is moved along too.
    /// Returns the freeze frame's ID.
    @discardableResult
    public mutating func addFreezeFrame(ofClip id: Clip.ID, at time: CMTime, lasting duration: CMTime, syncingTracks: Bool = false) -> Clip.ID? {
        let time = frames.floor(time)
        guard canFreezeFrame(ofClip: id, at: time), let (trackIndex, clip) = location(of: id) else { return nil }
        let duration = max(frames.nearest(duration), minimumClipDuration)
        var frozen = clip
        frozen.id = UUID()
        frozen.freezeTime = clip.shownFrameTime(time)
        frozen.speed = .normal
        frozen.speedCurve = nil
        frozen.isReversed = false
        frozen.isAudioDetached = true
        frozen.linkID = nil
        frozen.effects.removeAll { !$0.kind.isVideo }
        frozen.volume = Animatable(1)
        frozen.audioFadeIn = .zero
        frozen.audioFadeOut = .zero
        // The picture stays as it was at that moment.
        frozen.kenBurns = nil
        frozen.changeKeyframes(.hold(clip.localTime(time)))
        frozen.sourceRange = CMTimeRange(start: .zero, duration: duration)
        frozen.timelineStart = time
        let trackID = tracks[trackIndex].id
        if syncingTracks {
            insertTime(duration, at: time)
        } else {
            let linked = includingLinked([id])
            for index in tracks.indices where !tracks[index].isLocked && tracks[index].clips.contains(where: { linked.contains($0.id) }) {
                for clip in tracks[index].clips { splitClip(clip.id, at: time) }
                shiftClips(onTrackAt: index, from: time, by: duration)
            }
        }
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        tracks[index].insert(frozen)
        return frozen.id
    }
}
