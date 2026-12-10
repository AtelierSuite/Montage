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
            duration = min(duration, frames.floor(speed.timelineDuration(ofMedia: media - clip.sourceRange.start)))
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
            clip.sourceRange = CMTimeRange(start: clip.sourceRange.start, duration: speed.mediaDuration(ofTimeline: duration))
        }
        if ripple {
            shiftClips(onTrackAt: trackIndex, from: oldEnd, by: clip.timelineStart + duration - oldEnd, except: [id])
        }
        return location(of: id)?.clip != clip
    }
}
