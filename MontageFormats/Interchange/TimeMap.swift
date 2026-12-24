import CoreMedia
import MontageEngine

/// Which time of its media a clip shows at each time of its own, in
/// seconds: straight lines from point to point, carried on past the first
/// and last. How other editors write a reverse, a freeze or a speed ramp.
struct TimeMap {
    struct Point {
        var time: Double
        var media: Double
    }

    let points: [Point]

    /// Nil without two points at different times.
    init?(_ points: [Point]) {
        var kept: [Point] = []
        for point in points.sorted(by: { $0.time < $1.time }) where point.time.isFinite && point.media.isFinite {
            if let last = kept.last, point.time - last.time < 0.000_001 { continue }
            kept.append(point)
        }
        guard kept.count > 1 else { return nil }
        self.points = kept
    }

    /// The map with its media's times counted from another.
    func shifted(by offset: CMTime) -> TimeMap? {
        TimeMap(points.map { Point(time: $0.time, media: $0.media + offset.seconds) })
    }

    /// The speed of a straight line forwards from nothing.
    var constantRate: Double? {
        guard points.count == 2, abs(points[0].time) < 1e-9, abs(points[0].media) < 1e-9, points[1].media > 0 else { return nil }
        return points[1].media / points[1].time
    }

    func media(at time: Double) -> Double {
        let after = min(max(points.firstIndex { $0.time >= time } ?? points.count - 1, 1), points.count - 1)
        let (a, b) = (points[after - 1], points[after])
        return a.media + (b.media - a.media) * (time - a.time) / (b.time - a.time)
    }

    /// Plays a clip along the map from `start`, for `length` of the map's
    /// time, keeping its place and length on the timeline. False, leaving
    /// the clip as it is, for a map that goes both ways, one faster or
    /// slower than Montage plays, or a freeze with no picture.
    func apply(to clip: inout Clip, from start: Double, lasting length: Double, hasPicture: Bool) -> Bool {
        guard length > 0 else { return false }
        let end = start + length
        let inside = [start] + points.map(\.time).filter { $0 > start + 0.000_1 && $0 < end - 0.000_1 } + [end]
        let media = inside.map { self.media(at: $0) }
        let first = media[0], last = media[media.count - 1]
        guard let low = media.min(), let high = media.max() else { return false }
        if high - low < 0.001 {
            guard hasPicture else { return false }
            clip.freeze(at: Self.time(max(0, first)))
            return true
        }
        let isReversed = last < first
        let steps = zip(media, media.dropFirst()).map { isReversed ? $0 - $1 : $1 - $0 }
        guard steps.allSatisfy({ $0 > -0.000_1 }),
              let speed = ClipSpeed.imported(rate: (high - low) / clip.duration.seconds, allowsNormal: true) else { return false }
        let rates = zip(steps, zip(inside, inside.dropFirst())).map { $0 / ($1.1 - $1.0) }
        let isSteady = rates.allSatisfy { abs($0 - (high - low) / length) < 0.001 * (high - low) / length }
        clip.play(at: speed)
        clip.sourceRange.start = Self.time(max(0, low))
        clip.isReversed = isReversed
        // Each stretch at a speed of its own: a point at either end of it.
        // One that holds still creeps, as a curve never stops.
        clip.speedCurve = isSteady ? nil : SpeedCurve(points: rates.enumerated().flatMap { index, rate in
            [inside[index], inside[index + 1]].map { .init(position: ($0 - start) / length, rate: max(rate, 0.000_1)) }
        })
        return true
    }

    /// Fine enough to land on every frame of the common rates.
    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 720_000)
    }
}

extension Clip {
    /// The times to give a time map to play the clip as it does: how far
    /// into the clip, and the time in its media shown there.
    var timeMapPoints: [(offset: CMTime, media: CMTime)] {
        var positions = [0.0]
        if freezeTime == nil, let points = speedCurve?.points {
            for (a, b) in zip(points, points.dropFirst()) where b.position > a.position {
                // Along a slope in speed, straight lines close to it.
                let steps = a.rate == b.rate ? 1 : 8
                positions += (1...steps).map { a.position + (b.position - a.position) * Double($0) / Double(steps) }
            }
        } else {
            positions.append(1)
        }
        return positions.map { position in
            let offset = position >= 1 ? duration : CMTimeMultiplyByFloat64(duration, multiplier: position)
            return (offset, sourceTime(timelineStart + offset))
        }
    }

    /// Whether it plays its media any way but steadily forwards.
    var needsTimeMap: Bool { content.hasSourceTime && (isReversed || freezeTime != nil || speedCurve != nil) }
}
