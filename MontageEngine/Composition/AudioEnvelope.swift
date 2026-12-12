import CoreMedia

/// A level going from one value to another over a stretch of the timeline,
/// in the shape an audio mix's volume ramps take.
struct ParameterRamp: Equatable {
    var timeRange: CMTimeRange
    var start: Double
    var end: Double
}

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

    /// The fades that reach into part of the timeline, multiplied together,
    /// as straight ramps: none where nothing fades. Where fades overlap, the
    /// product is cut into short pieces so it stays close.
    static func ramps(of fades: [AudioFade], over range: CMTimeRange) -> [ParameterRamp] {
        guard range.duration > .zero else { return [] }
        let fades = fades.filter { $0.timelineRange.end > range.start && $0.timelineRange.start < range.end }
        guard !fades.isEmpty else { return [] }
        var cuts = Set([range.start, range.end])
        let overlaps = fades.indices.contains { i in
            fades.indices.contains { j in i < j && fades[i].timelineRange.intersection(fades[j].timelineRange).duration > .zero }
        }
        let pieces = overlaps ? 4 : 1
        for fade in fades {
            for piece in 0...pieces {
                let time = fade.timelineRange.start
                    + CMTimeMultiplyByRatio(fade.timelineRange.duration, multiplier: Int32(piece), divisor: Int32(pieces))
                if time > range.start && time < range.end { cuts.insert(time) }
            }
        }
        let times = cuts.sorted()
        func level(at time: CMTime) -> Double { fades.reduce(1) { $0 * $1.gain(at: time) } }
        return zip(times, times.dropFirst()).map { start, end in
            ParameterRamp(timeRange: CMTimeRange(start: start, end: end), start: level(at: start), end: level(at: end))
        }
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
}
