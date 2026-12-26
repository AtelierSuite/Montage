import CoreMedia
import Foundation

/// Which end of a clip an edit takes hold of.
public enum ClipEdge: Sendable {
    case start, end
}

/// How trimming one clip treats the clips after it on its track.
public enum TrimStyle: Sendable {
    /// Only the clip changes: it can't grow over its neighbours, and
    /// shortening it leaves a gap.
    case trim
    /// The clips after it on the track move with the edge, so no gap opens
    /// and nothing is covered: the track gets longer or shorter instead.
    case ripple
    /// The cut between the clip and the neighbour touching it moves, one
    /// growing as the other shrinks, so nothing else on the track moves.
    /// Without a neighbour touching that edge, it trims.
    case roll
}

// MARK: - Clips

extension Clip {
    /// Moves every keyframe of the clip's parameters, its effects' and their
    /// masks' along by `offset`, so after its start is trimmed by the
    /// opposite amount they stay on the same frames of the media.
    mutating func shiftKeyframes(by offset: CMTime) {
        guard offset != .zero else { return }
        retimeKeyframes { $0 + offset }
        content = content.shifted(by: offset)
    }

    /// Moves every keyframe of the clip's parameters and its effects' to a
    /// new time. Not its content's: only media changes speed, and media's
    /// content has no keyframes.
    mutating func retimeKeyframes(_ retime: @escaping (CMTime) -> CMTime) {
        changeKeyframes(.retime(retime))
    }

    /// Changes every keyframe of the clip's parameters and its effects'.
    mutating func changeKeyframes(_ retime: KeyframeChange) {
        volume = volume.retimed(retime)
        opacity = opacity.retimed(retime)
        transform.position = transform.position.retimed(retime)
        transform.scale = transform.scale.retimed(retime)
        transform.rotation = transform.rotation.retimed(retime)
        crop.changeKeyframes(retime)
        for index in effects.indices { effects[index].changeKeyframes(retime) }
        // The scale and position put back when Ken Burns comes off are on
        // the clip's time too, so they move with it.
        if var kenBurns {
            kenBurns.previousScale = kenBurns.previousScale.retimed(retime)
            kenBurns.previousPosition = kenBurns.previousPosition.retimed(retime)
            self.kenBurns = kenBurns
        }
    }

    /// Moves the clip's start to a time on the timeline, keeping its end,
    /// taking more or less of its media: the media under every frame left,
    /// and its keyframes, stay where they were. The caller keeps it within
    /// its media and at least a frame long.
    mutating func moveStart(to time: CMTime, isStill: Bool) {
        let delta = time - timelineStart
        let end = timelineRange.end
        // A still has no time of its own to take from, so it only gets longer.
        // Backwards, the start of the clip is the end of its media.
        let keepsSourceStart = isStill || isReversed
        let sourceStart = keepsSourceStart ? sourceRange.start : sourceRange.start + speed.mediaDuration(ofTimeline: delta)
        sourceRange = CMTimeRange(start: sourceStart, duration: speed.mediaDuration(ofTimeline: end - time))
        timelineStart = time
        // A still's keyframes stay put too, or the part of it after a split
        // would start its animation over.
        shiftKeyframes(by: .zero - delta)
    }

    /// Moves the clip's end to a time on the timeline, keeping its start.
    mutating func moveEnd(to time: CMTime) {
        let duration = speed.mediaDuration(ofTimeline: time - timelineStart)
        sourceRange = CMTimeRange(start: isReversed ? sourceRange.end - duration : sourceRange.start, duration: duration)
    }

    /// The part of the clip before a time inside it, and the part after,
    /// which show the same frames as the clip did, and whose sound doesn't
    /// fade at the cut. The part after keeps the
    /// clip's ID; the caller gives one of them its own.
    public func cut(at time: CMTime, isStill: Bool) -> (before: Clip, after: Clip) {
        var (before, after) = (self, self)
        before.audioFadeOut = .zero
        after.audioFadeIn = .zero
        guard let speedCurve, !isStill else {
            before.moveEnd(to: time)
            after.moveStart(to: time, isStill: isStill)
            return (before, after)
        }
        let (length, rest) = (localTime(time), timelineRange.end - time)
        let position = length.seconds / duration.seconds
        let played = sourceRange.duration.seconds * speedCurve.mediaFraction(at: position)
        // Speeds of a few digits, never too fast, so the parts' lengths work
        // out exactly and stay inside the media.
        func speed(_ media: Double, over timeline: CMTime) -> ClipSpeed {
            ClipSpeed(media: max(Int64(media / timeline.seconds * 10_000), 1), timeline: 10_000) ?? .normal
        }
        before.speed = speed(played, over: length)
        let playedBefore = before.speed.mediaDuration(ofTimeline: length)
        after.speed = speed((sourceRange.duration - playedBefore).seconds, over: rest)
        let playedAfter = after.speed.mediaDuration(ofTimeline: rest)
        before.speedCurve = speedCurve.part(from: 0, to: position)
        before.sourceRange = CMTimeRange(start: isReversed ? sourceRange.end - playedBefore : sourceRange.start, duration: playedBefore)
        after.speedCurve = speedCurve.part(from: position, to: 1)
        after.sourceRange = CMTimeRange(
            start: isReversed ? sourceRange.end - playedBefore - playedAfter : sourceRange.start + playedBefore, duration: playedAfter
        )
        after.timelineStart = time
        after.shiftKeyframes(by: .zero - length)
        return (before, after)
    }

    /// How much more of `media`, a length of the clip's media, there is
    /// before the clip's start as it plays, and after its end, on the
    /// timeline.
    func room(inMediaLasting media: CMTime) -> (before: CMTime, after: CMTime) {
        let (first, last) = (sourceRange.start, media - sourceRange.end)
        return (
            speed.timelineDuration(ofMedia: isReversed ? last : first), speed.timelineDuration(ofMedia: isReversed ? first : last)
        )
    }
}

/// What happens to a clip's keyframes when its timing changes.
enum KeyframeChange {
    /// Each moves to a new time.
    case retime((CMTime) -> CMTime)
    /// They go, leaving the values they give at a time.
    case hold(CMTime)
}

extension Effect {
    /// Moves every keyframe of the effect's parameters, and its mask's,
    /// along by `offset`.
    mutating func shiftKeyframes(by offset: CMTime) {
        guard offset != .zero else { return }
        changeKeyframes(.retime { $0 + offset })
    }

    /// Changes every keyframe of the effect's parameters, and its mask's.
    mutating func changeKeyframes(_ retime: KeyframeChange) {
        mask?.changeKeyframes(retime)
        switch kind {
        case .colorCorrection(var correction):
            correction.exposure = correction.exposure.retimed(retime)
            correction.brightness = correction.brightness.retimed(retime)
            correction.contrast = correction.contrast.retimed(retime)
            correction.saturation = correction.saturation.retimed(retime)
            correction.temperature = correction.temperature.retimed(retime)
            correction.tint = correction.tint.retimed(retime)
            correction.lift = correction.lift.retimed(retime)
            correction.gamma = correction.gamma.retimed(retime)
            correction.gain = correction.gain.retimed(retime)
            correction.lutIntensity = correction.lutIntensity.retimed(retime)
            kind = .colorCorrection(correction)
        case .mosaic(var mosaic):
            mosaic.scale = mosaic.scale.retimed(retime)
            mosaic.strength = mosaic.strength.retimed(retime)
            mosaic.firstColor = mosaic.firstColor.retimed(retime)
            mosaic.secondColor = mosaic.secondColor.retimed(retime)
            kind = .mosaic(mosaic)
        case .gain(var gain):
            gain.decibels = gain.decibels.retimed(retime)
            kind = .gain(gain)
        case .pan(var pan):
            pan.position = pan.position.retimed(retime)
            kind = .pan(pan)
        case .equalizer(var equalizer):
            for index in equalizer.bands.indices {
                equalizer.bands[index].frequency = equalizer.bands[index].frequency.retimed(retime)
                equalizer.bands[index].gain = equalizer.bands[index].gain.retimed(retime)
                equalizer.bands[index].bandwidth = equalizer.bands[index].bandwidth.retimed(retime)
            }
            kind = .equalizer(equalizer)
        case .delay(var delay):
            delay.time = delay.time.retimed(retime)
            delay.feedback = delay.feedback.retimed(retime)
            delay.mix = delay.mix.retimed(retime)
            kind = .delay(delay)
        case .reverb(var reverb):
            reverb.mix = reverb.mix.retimed(retime)
            kind = .reverb(reverb)
        case .unsupported:
            // Kept only to be written back out as it came in; its keyframes,
            // if any, aren't ones Montage reads.
            break
        }
    }
}

extension Mask {
    /// Moves every keyframe of the mask's parameters along by `offset`.
    mutating func shiftKeyframes(by offset: CMTime) {
        changeKeyframes(.retime { $0 + offset })
    }

    mutating func changeKeyframes(_ retime: KeyframeChange) {
        center = center.retimed(retime)
        size = size.retimed(retime)
        rotation = rotation.retimed(retime)
        feather = feather.retimed(retime)
        path = path.retimed(retime)
    }
}

extension Animatable {
    /// The same parameter with every keyframe moved along by `offset`.
    func shifted(by offset: CMTime) -> Animatable {
        guard isAnimated, offset != .zero else { return self }
        var keyframes = self.keyframes
        for index in keyframes.indices { keyframes[index].time = keyframes[index].time + offset }
        return Animatable(value, keyframes: keyframes)
    }

    /// The same parameter with every keyframe changed.
    func retimed(_ change: KeyframeChange) -> Animatable {
        guard isAnimated else { return self }
        switch change {
        case .retime(let retime):
            var keyframes = self.keyframes
            for index in keyframes.indices { keyframes[index].time = retime(keyframes[index].time) }
            return Animatable(value, keyframes: keyframes)
        case .hold(let time):
            return Animatable(value(at: time))
        }
    }
}

// MARK: - Trimming and splitting

extension Project {
    /// The shortest a clip can be trimmed to: one frame.
    public var minimumClipDuration: CMTime { settings.frameDuration }

    /// The project's frame grid, which edits land clips' times on.
    public var frames: FrameTime { FrameTime(frameDuration: settings.frameDuration) }

    /// How long a new clip of a whole media item lasts, in whole frames: a
    /// still for the default length, other media for all of it but a part
    /// frame at the end, unless it's shorter than a frame. Nil for media
    /// with no length.
    func newClipDuration(of item: MediaItem) -> CMTime? {
        if item.kind == .image { return max(frames.nearest(Self.defaultImageDuration), minimumClipDuration) }
        let duration = item.metadata.duration
        guard duration.isNumeric, duration > .zero else { return nil }
        let whole = frames.floor(duration)
        return whole > .zero ? whole : duration
    }

    /// Where a clip is: the index of its track, and the clip.
    public func location(of id: Clip.ID) -> (trackIndex: Int, clip: Clip)? {
        for (index, track) in tracks.enumerated() {
            if let clip = track.clip(id: id) { return (index, clip) }
        }
        return nil
    }

    /// Whether a clip has no time of its own (a still image, text, a shape
    /// or a freeze frame), so it can be made as long as it's wanted.
    public func isStill(_ clip: Clip) -> Bool {
        !clip.content.hasSourceTime || clip.freezeTime != nil || mediaItem(id: clip.mediaID)?.kind == .image
    }

    /// How long a clip's media runs, which it can't be trimmed past. Nil for
    /// a still, or media that isn't in the project, which don't hold it back.
    func mediaDuration(of clip: Clip) -> CMTime? {
        guard !isStill(clip), let item = mediaItem(id: clip.mediaID) else { return nil }
        let duration = item.metadata.duration
        return duration.isNumeric && duration > .zero ? duration : nil
    }

    /// The latest a clip's end can be moved to before it runs out of media.
    private func latestEnd(of clip: Clip) -> CMTime? {
        mediaDuration(of: clip).map { frames.floor(clip.timelineRange.end + clip.room(inMediaLasting: $0).after) }
    }

    /// The earliest a clip's start can be moved to before it runs out of
    /// media, or the timeline's start.
    private func earliestStart(of clip: Clip) -> CMTime {
        guard let media = mediaDuration(of: clip) else { return .zero }
        return frames.ceiling(max(.zero, clip.timelineStart - clip.room(inMediaLasting: media).before))
    }

    /// The clips either side of one on its track.
    func neighbours(of clip: Clip, onTrackAt index: Int) -> (before: Clip?, after: Clip?) {
        let clips = tracks[index].clips
        let before = clips.last { $0.id != clip.id && $0.timelineRange.end <= clip.timelineStart }
        let after = clips.first { $0.id != clip.id && $0.timelineStart >= clip.timelineRange.end }
        return (before, after)
    }

    /// Moves one edge of a clip as near to a time on the timeline as it can
    /// go: not past its media, not shorter than a frame, and, depending on
    /// the style, not over its neighbours. Returns where the edge ended up,
    /// or nil if the clip isn't in the project.
    ///
    /// The time is taken to the nearest frame first, so the clip's edges
    /// stay on the project's frame grid.
    ///
    /// Rippling the start keeps the clip where it starts and moves what
    /// comes after it instead, so the returned time is the clip's new end
    /// moved back by its old length: where the start would have gone.
    @discardableResult
    public mutating func trimClip(_ id: Clip.ID, edge: ClipEdge, to time: CMTime, style: TrimStyle = .trim) -> CMTime? {
        guard let (trackIndex, clip) = location(of: id), !tracks[trackIndex].isLocked else { return nil }
        let time = frames.nearest(time)
        if style == .roll, let rolled = roll(clip, onTrackAt: trackIndex, edge: edge, to: time) { return rolled }
        let minimum = minimumClipDuration
        let (before, after) = neighbours(of: clip, onTrackAt: trackIndex)
        let isStill = isStill(clip)

        switch (edge, style) {
        case (.end, .ripple):
            var end = max(time, clip.timelineStart + minimum)
            if let latest = latestEnd(of: clip) { end = min(end, latest) }
            let delta = end - clip.timelineRange.end
            shiftClips(onTrackAt: trackIndex, from: clip.timelineRange.end, by: delta, except: [id])
            tracks[trackIndex].update(id) { $0.moveEnd(to: end) }
            return end

        case (.end, _):
            var end = max(time, clip.timelineStart + minimum)
            if let latest = latestEnd(of: clip) { end = min(end, latest) }
            if let after { end = min(end, after.timelineStart) }
            end = max(end, clip.timelineStart + minimum)
            tracks[trackIndex].update(id) { $0.moveEnd(to: end) }
            return end

        case (.start, .ripple):
            // The clip stays where it starts; taking `delta` more or less of
            // its media off the front moves what follows it the other way.
            var delta = min(time - clip.timelineStart, clip.duration - minimum)
            if !isStill { delta = max(delta, .zero - frames.floor(clip.room(inMediaLasting: mediaDuration(of: clip) ?? clip.sourceRange.end).before)) }
            let oldEnd = clip.timelineRange.end
            tracks[trackIndex].update(id) { clip in
                clip.moveStart(to: clip.timelineStart + delta, isStill: isStill)
                clip.timelineStart = clip.timelineStart - delta
            }
            shiftClips(onTrackAt: trackIndex, from: oldEnd, by: .zero - delta, except: [id])
            return clip.timelineStart + delta

        case (.start, _):
            var start = min(time, clip.timelineRange.end - minimum)
            start = max(start, earliestStart(of: clip))
            if let before { start = max(start, before.timelineRange.end) }
            start = min(start, clip.timelineRange.end - minimum)
            tracks[trackIndex].update(id) { $0.moveStart(to: start, isStill: isStill) }
            return start
        }
    }

    /// Moves the cut at one edge of a clip, if a clip touches it there: the
    /// clip and its neighbour change length together. Nil if nothing touches
    /// that edge, to be trimmed instead.
    private mutating func roll(_ clip: Clip, onTrackAt trackIndex: Int, edge: ClipEdge, to time: CMTime) -> CMTime? {
        let (before, after) = neighbours(of: clip, onTrackAt: trackIndex)
        let left: Clip, right: Clip
        switch edge {
        case .start:
            guard let before, before.timelineRange.end == clip.timelineStart else { return nil }
            (left, right) = (before, clip)
        case .end:
            guard let after, after.timelineStart == clip.timelineRange.end else { return nil }
            (left, right) = (clip, after)
        }
        let minimum = minimumClipDuration
        var cut = time
        cut = max(cut, left.timelineStart + minimum, earliestStart(of: right))
        if let latest = latestEnd(of: left) { cut = min(cut, latest) }
        cut = min(cut, right.timelineRange.end - minimum)
        // Clips too short to roll either way leave the cut where it is.
        guard cut >= left.timelineStart + minimum else { return left.timelineRange.end }
        let isStill = isStill(right)
        tracks[trackIndex].update(left.id) { $0.moveEnd(to: cut) }
        tracks[trackIndex].update(right.id) { $0.moveStart(to: cut, isStill: isStill) }
        return cut
    }

    /// Moves every clip on a track that starts at or after a time along by
    /// an offset.
    mutating func shiftClips(onTrackAt index: Int, from time: CMTime, by offset: CMTime, except ids: Set<Clip.ID> = []) {
        guard offset != .zero, !tracks[index].isLocked else { return }
        for clip in tracks[index].clips where clip.timelineStart >= time && !ids.contains(clip.id) {
            tracks[index].update(clip.id) { $0.timelineStart = $0.timelineStart + offset }
        }
    }

    /// Cuts a clip in two at a time on the timeline. The part after the cut
    /// becomes a new clip, with the same media, settings and effects, and
    /// its keyframes moved so they stay where they were, and takes over the
    /// transition out of the clip, if it has one. Returns the new
    /// clip's ID, or nil if the time, taken to the nearest frame, isn't
    /// inside the clip, at least a frame from either end.
    @discardableResult
    public mutating func splitClip(_ id: Clip.ID, at time: CMTime) -> Clip.ID? {
        guard let (trackIndex, clip) = location(of: id), !tracks[trackIndex].isLocked else { return nil }
        let time = frames.nearest(time)
        let minimum = minimumClipDuration
        guard time >= clip.timelineStart + minimum, time <= clip.timelineRange.end - minimum else { return nil }
        var (before, after) = clip.cut(at: time, isStill: isStill(clip))
        after.id = UUID()
        tracks[trackIndex].update(id) { $0 = before }
        tracks[trackIndex].insert(after)
        // The part that ends where the clip did leads into what follows.
        moveOutgoingTransition(from: id, to: after.id)
        return after.id
    }

    /// Cuts the given clips, or every clip if there are none given, wherever
    /// they're under a time. Returns the new clips' IDs.
    @discardableResult
    public mutating func splitClips(_ ids: Set<Clip.ID>? = nil, at time: CMTime) -> [Clip.ID] {
        let clips = tracks.flatMap(\.clips).filter { ids?.contains($0.id) ?? true }
        return clips.compactMap { splitClip($0.id, at: time) }
    }
}
