import Foundation

/// How a clip's speed changes from its start to its end: faster here and
/// slower there, around the clip's own speed, so it lasts as long and plays
/// as much of its media as it would at a steady one.
///
/// The curve is fitted to the clip, so it stretches as the clip is trimmed.
public struct SpeedCurve: Hashable, Sendable {
    public struct Point: Hashable, Codable, Sendable {
        /// Where it is through the clip, from 0 to 1.
        public var position: Double
        /// How fast the media plays there, against the other points.
        public var rate: Double

        public init(position: Double, rate: Double) {
            self.position = position
            self.rate = rate
        }
    }

    /// From the clip's start to its end, with one at each. The speed goes
    /// evenly from each to the next.
    public let points: [Point]

    /// Nil unless there are at least two points, each faster than nothing.
    public init?(points: [Point]) {
        var points = points.filter { $0.position.isFinite && $0.rate.isFinite && $0.rate > 0 }
            .map { Point(position: min(max($0.position, 0), 1), rate: $0.rate) }
            .sorted { $0.position < $1.position }
        guard points.count > 1, let first = points.first, let last = points.last, first.position < last.position else { return nil }
        points[0].position = 0
        points[points.count - 1].position = 1
        self.points = points
    }

    private init(_ rates: [Double]) {
        points = rates.enumerated().map { Point(position: Double($0) / Double(rates.count - 1), rate: $1) }
    }

    /// The curves to choose from.
    public enum Preset: String, CaseIterable, Sendable {
        case speedUp, slowDown, slowMiddle, fastMiddle

        public var curve: SpeedCurve {
            switch self {
            case .speedUp: SpeedCurve([0.4, 0.7, 1.6, 2.2])
            case .slowDown: SpeedCurve([2.2, 1.6, 0.7, 0.4])
            case .slowMiddle: SpeedCurve([2, 2, 0.4, 0.4, 2, 2])
            case .fastMiddle: SpeedCurve([0.5, 0.5, 2.5, 2.5, 0.5, 0.5])
            }
        }
    }

    public var preset: Preset? { Preset.allCases.first { $0.curve == self } }

    /// The rate at a place through the clip, against the other points.
    func rate(at position: Double) -> Double {
        let position = min(max(position, 0), 1)
        guard let after = points.firstIndex(where: { $0.position >= position }), after > 0 else { return points[0].rate }
        let (a, b) = (points[after - 1], points[after])
        guard b.position > a.position else { return b.rate }
        return a.rate + (b.rate - a.rate) * (position - a.position) / (b.position - a.position)
    }

    private func area(to position: Double) -> Double {
        var total = 0.0
        for (a, b) in zip(points, points.dropFirst()) where a.position < position {
            let end = min(b.position, position)
            total += (a.rate + rate(at: end)) / 2 * (end - a.position)
        }
        return total
    }

    /// How much of the media, from 0 to 1, has played by a place through the
    /// clip.
    public func mediaFraction(at position: Double) -> Double {
        position <= 0 ? 0 : position >= 1 ? 1 : area(to: position) / area(to: 1)
    }

    /// The curve over a part of the clip, for a clip cut out of it.
    func part(from start: Double, to end: Double) -> SpeedCurve? {
        guard end > start else { return nil }
        let inside = points.filter { $0.position > start && $0.position < end }
        return SpeedCurve(points: ([Point(position: start, rate: rate(at: start))] + inside + [Point(position: end, rate: rate(at: end))]).map {
            Point(position: ($0.position - start) / (end - start), rate: $0.rate)
        })
    }

    /// The curve played backwards.
    var reversed: SpeedCurve {
        SpeedCurve(points: points.map { Point(position: 1 - $0.position, rate: $0.rate) }) ?? self
    }
}

extension SpeedCurve: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let curve = SpeedCurve(points: try container.decode([Point].self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "A speed curve needs two points")
        }
        self = curve
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(points)
    }
}
