import CoreMedia
import MontageEngine

extension ClipSpeed {
    /// The slowest and fastest constant speeds importers bring in.
    static let importable: ClosedRange<Double> = 0.01...100

    /// A constant, forward speed from another editor, by how many times
    /// normal it plays; nil for reverse, a freeze, one too extreme, or
    /// normal unless that's allowed.
    static func imported(rate: Double, allowsNormal: Bool = false) -> ClipSpeed? {
        guard importable.contains(rate) else { return nil }
        if abs(rate - 1) <= 0.000_001 { return allowsNormal ? .normal : nil }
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

    /// Holds one frame of the media, silently, keeping where the clip is
    /// and how long it lasts.
    mutating func freeze(at time: CMTime) {
        let timeline = duration
        speed = .normal
        speedCurve = nil
        isReversed = false
        freezeTime = time
        isAudioDetached = true
        sourceRange = CMTimeRange(start: .zero, duration: timeline)
    }
}
