import CoreGraphics
import CoreMedia
import MontageEngine

/// How Resolve shapes the change between two keyframes, the same in its
/// projects and its OpenTimelineIO files.
enum ResolveCurve {
    /// The curve from a keyframe to one `span` frames later and `rise` more
    /// in value. Handles are frames and value from their own keyframe.
    static func interpolation(out: CGPoint?, in back: CGPoint?, span: Double, rise: Double) -> Interpolation {
        let out = out ?? .zero
        let back = back ?? .zero
        guard out != .zero || back != .zero, span > 0, rise != 0 else { return .linear }
        return .bezier(TimingCurve(x1: out.x / span, y1: out.y / rise, x2: 1 + back.x / span, y2: 1 + back.y / rise))
    }

    /// Pan and tilt, each over the clip, as one position. A keyframe of
    /// either is one of the position, the other's value there taken from
    /// its own curve. Each stretch to the next keyframe follows the curve
    /// of whichever of the two has keyframes at both its ends and moves
    /// over it, pan first.
    static func position(
        pan: Animatable<Double>, tilt: Animatable<Double>, point: (Double, Double) -> CGPoint
    ) -> Animatable<CGPoint> {
        let times = Set((pan.keyframes + tilt.keyframes).map(\.time)).sorted()
        guard !times.isEmpty else { return Animatable(point(pan.value, tilt.value)) }
        func interpolation(of curve: Animatable<Double>, from start: CMTime, to end: CMTime) -> Interpolation? {
            guard let index = curve.keyframes.firstIndex(where: { $0.time == start }), index + 1 < curve.keyframes.count,
                  curve.keyframes[index + 1].time == end, curve.keyframes[index].value != curve.keyframes[index + 1].value else {
                return nil
            }
            return curve.keyframes[index].interpolation
        }
        let keyframes = times.indices.map { index in
            let time = times[index]
            let next = index + 1 < times.count ? times[index + 1] : nil
            let shape = next.flatMap { interpolation(of: pan, from: time, to: $0) ?? interpolation(of: tilt, from: time, to: $0) }
            return Keyframe(time: time, value: point(pan.value(at: time), tilt.value(at: time)), interpolation: shape ?? .linear)
        }
        return Animatable(keyframes[0].value, keyframes: keyframes)
    }
}
