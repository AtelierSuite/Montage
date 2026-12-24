import CoreGraphics
import CoreMedia
import Foundation

/// Something placed on the timeline: a stretch of a media item, a still
/// image, text or a shape.
///
/// The clip takes `sourceRange` out of its media and plays it from
/// `timelineStart`, at its `speed`. Content with no time of its own (a
/// still, text, a shape) only uses the range's duration. Its parameters' keyframes are timed from the clip's own
/// start, so moving the clip takes them with it.
public struct Clip: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var content: ClipContent
    /// The part of the media the clip plays, in the media's own time.
    public var sourceRange: CMTimeRange
    /// Where the clip starts on the timeline.
    public var timelineStart: CMTime

    /// 1 is the media's own level, 0 is silent.
    public var volume: Animatable<Double>
    /// 1 is opaque.
    public var opacity: Animatable<Double>
    public var transform: ClipTransform
    /// How the picture mixes with the layers under it.
    public var blendMode: BlendMode
    /// Whether the clip's audio has been split off into a clip of its own,
    /// so this one plays only its picture.
    public var isAudioDetached: Bool
    /// Applied in order.
    public var effects: [Effect]
    /// How the picture is fitted into the frame before it's transformed.
    public var fit: FrameFit
    /// Set while the clip pans and zooms (see `applyKenBurns`).
    public var kenBurns: KenBurnsMotion?
    /// How fast the media plays: the clip lasts `sourceRange` at this speed.
    /// Only media with time of its own plays at another speed than normal.
    public var speed = ClipSpeed.normal
    /// Whether the clip's sound keeps its pitch at another speed, rather
    /// than going up or down with it.
    public var preservesPitch = true
    /// How the speed goes up and down through the clip, around `speed`.
    public var speedCurve: SpeedCurve?
    /// Whether the media plays backwards, from the end of `sourceRange` to
    /// its start.
    public var isReversed = false
    /// The time in the media of the one frame the clip shows all through,
    /// silently, if it's a freeze frame. It can then be any length, as a
    /// still can.
    public var freezeTime: CMTime?
    /// Shared by a video clip and the sound detached from it, which are
    /// selected, moved, trimmed and deleted together until they're unlinked.
    public var linkID: UUID?
    /// How long the clip's sound takes to come up from silence at its
    /// start, and to go down to silence at its end.
    public var audioFadeIn = CMTime.zero
    public var audioFadeOut = CMTime.zero
    /// How much of the picture is cut away at each edge.
    public var crop = ClipCrop()

    /// A clip of a media item: a stretch of a video or a sound, or a still.
    public init(
        id: UUID = UUID(), mediaID: MediaItem.ID, sourceRange: CMTimeRange, timelineStart: CMTime = .zero,
        volume: Animatable<Double> = Animatable(1), opacity: Animatable<Double> = Animatable(1),
        transform: ClipTransform = ClipTransform(), blendMode: BlendMode = .normal, isAudioDetached: Bool = false,
        effects: [Effect] = []
    ) {
        self.init(
            id: id, content: .media(mediaID), sourceRange: sourceRange, timelineStart: timelineStart, volume: volume,
            opacity: opacity, transform: transform, blendMode: blendMode, isAudioDetached: isAudioDetached, effects: effects
        )
    }

    public init(
        id: UUID = UUID(), content: ClipContent, sourceRange: CMTimeRange, timelineStart: CMTime = .zero,
        volume: Animatable<Double> = Animatable(1), opacity: Animatable<Double> = Animatable(1),
        transform: ClipTransform = ClipTransform(), blendMode: BlendMode = .normal, isAudioDetached: Bool = false,
        effects: [Effect] = [], fit: FrameFit = .fit
    ) {
        self.id = id
        self.content = content
        self.sourceRange = sourceRange
        self.timelineStart = timelineStart
        self.volume = volume
        self.opacity = opacity
        self.transform = transform
        self.blendMode = blendMode
        self.isAudioDetached = isAudioDetached
        self.effects = effects
        self.fit = fit
    }

    /// The library item the clip is made from; nil for text and shapes.
    public var mediaID: MediaItem.ID? { content.mediaID }

    /// How long the clip lasts on the timeline.
    public var duration: CMTime { speed.timelineDuration(ofMedia: sourceRange.duration) }

    /// Where the clip sits on the timeline.
    public var timelineRange: CMTimeRange {
        CMTimeRange(start: timelineStart, duration: duration)
    }

    /// A time on the timeline, as a time from the clip's start: the time its
    /// keyframes are measured in.
    public func localTime(_ timelineTime: CMTime) -> CMTime {
        timelineTime - timelineStart
    }

    /// A time on the timeline, as a time in the clip's media.
    public func sourceTime(_ timelineTime: CMTime) -> CMTime {
        if let freezeTime { return freezeTime }
        var played = speed.mediaDuration(ofTimeline: localTime(timelineTime))
        if let speedCurve, duration > .zero {
            played = CMTimeMultiplyByFloat64(
                sourceRange.duration, multiplier: speedCurve.mediaFraction(at: localTime(timelineTime).seconds / duration.seconds)
            )
        }
        return isReversed ? sourceRange.end - played : sourceRange.start + played
    }

    /// A time in the clip's media within the frame shown at a time on the
    /// timeline. Backwards, a frame starts showing at its end.
    public func shownFrameTime(_ timelineTime: CMTime) -> CMTime {
        let time = sourceTime(timelineTime)
        return isReversed && freezeTime == nil ? max(time - CMTime(value: 1, timescale: 120), sourceRange.start) : time
    }
}

extension Clip: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, content, mediaID, sourceRange, timelineStart, volume, opacity, transform, blendMode, isAudioDetached,
             effects, fit, kenBurns, speed, preservesPitch, linkID, audioFadeIn, audioFadeOut, crop, speedCurve,
             isReversed, freezeTime
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        // Clips saved before there was anything but media name only their media.
        content = try container.decodeIfPresent(ClipContent.self, forKey: .content)
            ?? .media(try container.decode(MediaItem.ID.self, forKey: .mediaID))
        sourceRange = try container.decode(CMTimeRange.self, forKey: .sourceRange)
        timelineStart = try container.decode(CMTime.self, forKey: .timelineStart)
        volume = try container.decodeIfPresent(Animatable<Double>.self, forKey: .volume) ?? Animatable(1)
        opacity = try container.decodeIfPresent(Animatable<Double>.self, forKey: .opacity) ?? Animatable(1)
        transform = try container.decodeIfPresent(ClipTransform.self, forKey: .transform) ?? ClipTransform()
        blendMode = try container.decodeIfPresent(BlendMode.self, forKey: .blendMode) ?? .normal
        isAudioDetached = try container.decodeIfPresent(Bool.self, forKey: .isAudioDetached) ?? false
        effects = try container.decodeIfPresent([Effect].self, forKey: .effects) ?? []
        fit = try container.decodeIfPresent(FrameFit.self, forKey: .fit) ?? .fit
        kenBurns = try container.decodeIfPresent(KenBurnsMotion.self, forKey: .kenBurns)
        speed = try container.decodeIfPresent(ClipSpeed.self, forKey: .speed) ?? .normal
        preservesPitch = try container.decodeIfPresent(Bool.self, forKey: .preservesPitch) ?? true
        linkID = try container.decodeIfPresent(UUID.self, forKey: .linkID)
        audioFadeIn = try container.contains(.audioFadeIn) ? container.decode(CMTime.self, forKey: .audioFadeIn) : .zero
        audioFadeOut = try container.contains(.audioFadeOut) ? container.decode(CMTime.self, forKey: .audioFadeOut) : .zero
        crop = try container.decodeIfPresent(ClipCrop.self, forKey: .crop) ?? ClipCrop()
        speedCurve = try? container.decodeIfPresent(SpeedCurve.self, forKey: .speedCurve)
        isReversed = try container.decodeIfPresent(Bool.self, forKey: .isReversed) ?? false
        freezeTime = try container.contains(.freezeTime) ? container.decode(CMTime.self, forKey: .freezeTime) : nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(content, forKey: .content)
        // Builds from before content types read only this, so media clips
        // still open in them.
        try container.encodeIfPresent(content.mediaID, forKey: .mediaID)
        try container.encode(sourceRange, forKey: .sourceRange)
        try container.encode(timelineStart, forKey: .timelineStart)
        try container.encode(volume, forKey: .volume)
        try container.encode(opacity, forKey: .opacity)
        try container.encode(transform, forKey: .transform)
        try container.encode(blendMode, forKey: .blendMode)
        try container.encode(isAudioDetached, forKey: .isAudioDetached)
        try container.encode(effects, forKey: .effects)
        try container.encode(fit, forKey: .fit)
        try container.encodeIfPresent(kenBurns, forKey: .kenBurns)
        if !speed.isNormal { try container.encode(speed, forKey: .speed) }
        if !preservesPitch { try container.encode(preservesPitch, forKey: .preservesPitch) }
        try container.encodeIfPresent(linkID, forKey: .linkID)
        if audioFadeIn > .zero { try container.encode(audioFadeIn, forKey: .audioFadeIn) }
        if audioFadeOut > .zero { try container.encode(audioFadeOut, forKey: .audioFadeOut) }
        if !crop.isEmpty { try container.encode(crop, forKey: .crop) }
        try container.encodeIfPresent(speedCurve, forKey: .speedCurve)
        if isReversed { try container.encode(isReversed, forKey: .isReversed) }
        if let freezeTime { try container.encode(freezeTime, forKey: .freezeTime) }
    }
}

/// Where a clip's picture sits in the frame. The identity fits the picture
/// into the frame, centred, keeping its shape.
public struct ClipTransform: Equatable, Sendable, Codable {
    /// The picture's centre, as a fraction of the frame: (0.5, 0.5) is the
    /// middle, (0, 0) the top-left corner.
    public var position = Animatable(CGPoint(x: 0.5, y: 0.5))
    /// 1 fits the frame.
    public var scale = Animatable(1.0)
    /// Clockwise, in degrees.
    public var rotation = Animatable(0.0)

    public init() {}
}

extension ClipTransform {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        position = try container.decode(.position, or: position)
        scale = try container.decode(.scale, or: scale)
        rotation = try container.decode(.rotation, or: rotation)
    }
}
