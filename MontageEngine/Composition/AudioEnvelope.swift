import CoreMedia

/// A clip's sound going up or down in level over a stretch of the timeline:
/// a fade in or out, or one side of a crossfade.
struct AudioFade: Equatable {
    var timelineRange: CMTimeRange
    var from: Double
    var to: Double

    /// The level the fade gives at a time: `from` before it, `to` after.
    func gain(at time: CMTime) -> Double {
        guard timelineRange.duration > .zero else { return to }
        let progress = (time - timelineRange.start).seconds / timelineRange.duration.seconds
        return from + (to - from) * min(max(progress, 0), 1)
    }
}

extension Clip {
    /// The clip's own fades in and out, kept within it and from crossing.
    var ownAudioFades: [AudioFade] {
        let duration = self.duration
        let fadeIn = min(max(audioFadeIn, .zero), duration)
        let fadeOut = min(max(audioFadeOut, .zero), duration - fadeIn)
        var fades: [AudioFade] = []
        if fadeIn > .zero {
            fades.append(AudioFade(timelineRange: CMTimeRange(start: timelineStart, duration: fadeIn), from: 0, to: 1))
        }
        if fadeOut > .zero {
            fades.append(AudioFade(timelineRange: CMTimeRange(start: timelineRange.end - fadeOut, duration: fadeOut), from: 1, to: 0))
        }
        return fades
    }

    /// The clip's level over part of the timeline, as the straight ramps
    /// an audio mix takes: its volume, keyframes and all, times each fade
    /// that reaches into the part. Fades are cut into short pieces where
    /// the volume changes too, so the product stays close.
    func volumeRamps(over range: CMTimeRange, fades: [AudioFade]) -> [ParameterRamp] {
        guard range.duration > .zero else { return [] }
        let fades = fades.filter { $0.timelineRange.end > range.start && $0.timelineRange.start < range.end }
        guard !fades.isEmpty || volume.isAnimated else { return [] }
        var cuts = Set([range.start, range.end])
        for ramp in volume.ramps(over: range, clipStart: timelineStart) {
            cuts.insert(ramp.timeRange.start)
            cuts.insert(ramp.timeRange.end)
        }
        let pieces = volume.isAnimated ? 4 : 1
        for fade in fades {
            for piece in 0...pieces {
                let time = fade.timelineRange.start
                    + CMTimeMultiplyByRatio(fade.timelineRange.duration, multiplier: Int32(piece), divisor: Int32(pieces))
                if time > range.start && time < range.end { cuts.insert(time) }
            }
        }
        let times = cuts.sorted()
        func level(at time: CMTime) -> Double {
            fades.reduce(volume.value(at: localTime(time))) { $0 * $1.gain(at: time) }
        }
        return zip(times, times.dropFirst()).map { start, end in
            ParameterRamp(timeRange: CMTimeRange(start: start, end: end), start: level(at: start), end: level(at: end))
        }
    }
}
