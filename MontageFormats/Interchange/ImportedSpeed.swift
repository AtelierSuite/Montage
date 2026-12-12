import CoreMedia
import MontageEngine

extension ClipSpeed {
    /// The slowest and fastest constant speeds importers bring in.
    static let importable: ClosedRange<Double> = 0.01...100

    /// A constant, forward speed from another editor, by how many times
    /// normal it plays; nil for normal, reverse, a freeze or one too extreme.
    static func imported(rate: Double) -> ClipSpeed? {
        guard importable.contains(rate), abs(rate - 1) > 0.000_001 else { return nil }
        return ClipSpeed(rate: rate)
    }
}

extension Clip {
    /// Plays the clip at `speed`, keeping where it is and how long it lasts
    /// on the timeline, and where in its media it starts.
    mutating func play(at speed: ClipSpeed) {
        let timeline = duration
        self.speed = speed
        sourceRange.duration = speed.mediaDuration(ofTimeline: timeline)
    }
}
