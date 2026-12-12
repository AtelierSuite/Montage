import CoreGraphics
import CoreMedia

/// How much of a clip's picture is cut away at each edge, as fractions of
/// the picture fitted into the frame, before the clip's transform, so the
/// crop moves, scales and turns with the clip.
public struct ClipCrop: Equatable, Sendable {
    public var left: Animatable<Double>
    public var right: Animatable<Double>
    public var top: Animatable<Double>
    public var bottom: Animatable<Double>
    /// How wide the soft edge is, as a fraction of the picture's width; 0 is
    /// a sharp edge.
    public var softness: Animatable<Double>

    public init(left: Double = 0, right: Double = 0, top: Double = 0, bottom: Double = 0, softness: Double = 0) {
        self.left = Animatable(left)
        self.right = Animatable(right)
        self.top = Animatable(top)
        self.bottom = Animatable(bottom)
        self.softness = Animatable(softness)
    }

    /// Whether the crop cuts nothing away and isn't keyframed.
    public var isEmpty: Bool { self == ClipCrop() }

    /// The part of the picture left at a time, as a fraction of it: (0, 0)
    /// its top-left corner, (1, 1) its bottom-right. Edges cut past each
    /// other leave nothing, at the point they meet.
    public func visibleRect(at time: CMTime) -> CGRect {
        let left = Self.clamped(left.value(at: time))
        let right = Self.clamped(right.value(at: time))
        let top = Self.clamped(top.value(at: time))
        let bottom = Self.clamped(bottom.value(at: time))
        let x = min(left, 1 - right)
        let y = min(top, 1 - bottom)
        return CGRect(x: x, y: y, width: max(0, 1 - right - left), height: max(0, 1 - bottom - top))
    }

    /// The soft edge's width at a time, as a fraction of the picture's width.
    public func softness(at time: CMTime) -> Double {
        max(0, softness.value(at: time))
    }

    private static func clamped(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    /// Visits the crop's parameters.
    public mutating func visitParameters(_ visitor: inout some AnimatableVisitor) {
        visitor.visit(&left)
        visitor.visit(&right)
        visitor.visit(&top)
        visitor.visit(&bottom)
        visitor.visit(&softness)
    }

    mutating func shiftKeyframes(by offset: CMTime) {
        left = left.shifted(by: offset)
        right = right.shifted(by: offset)
        top = top.shifted(by: offset)
        bottom = bottom.shifted(by: offset)
        softness = softness.shifted(by: offset)
    }

    mutating func retimeKeyframes(_ retime: (CMTime) -> CMTime) {
        left = left.retimed(retime)
        right = right.retimed(retime)
        top = top.retimed(retime)
        bottom = bottom.retimed(retime)
        softness = softness.retimed(retime)
    }
}

extension ClipCrop: Codable {
    private enum CodingKeys: String, CodingKey {
        case left, right, top, bottom, softness
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        left = try container.decodeIfPresent(Animatable<Double>.self, forKey: .left) ?? left
        right = try container.decodeIfPresent(Animatable<Double>.self, forKey: .right) ?? right
        top = try container.decodeIfPresent(Animatable<Double>.self, forKey: .top) ?? top
        bottom = try container.decodeIfPresent(Animatable<Double>.self, forKey: .bottom) ?? bottom
        softness = try container.decodeIfPresent(Animatable<Double>.self, forKey: .softness) ?? softness
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(left, forKey: .left)
        try container.encode(right, forKey: .right)
        try container.encode(top, forKey: .top)
        try container.encode(bottom, forKey: .bottom)
        try container.encode(softness, forKey: .softness)
    }
}
