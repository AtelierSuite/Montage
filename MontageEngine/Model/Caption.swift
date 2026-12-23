import CoreGraphics
import CoreMedia
import Foundation

/// Words shown over the picture for a stretch of the timeline.
public struct Caption: Identifiable, Equatable, Sendable {
    public var id: UUID
    /// Where it shows on the timeline.
    public var timelineRange: CMTimeRange
    public var text: String

    public init(id: UUID = UUID(), timelineRange: CMTimeRange, text: String) {
        self.id = id
        self.timelineRange = timelineRange
        self.text = text
    }
}

extension Caption: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, start, duration, text
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        timelineRange = CMTimeRange(start: try container.decode(CMTime.self, forKey: .start),
                                    duration: try container.decode(CMTime.self, forKey: .duration))
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(timelineRange.start, forKey: .start)
        try container.encode(timelineRange.duration, forKey: .duration)
        try container.encode(text, forKey: .text)
    }
}

/// The project's captions, which all look the same and go in the same place,
/// over every layer.
public struct CaptionTrack: Equatable, Sendable {
    /// In time order, none starting before the one ahead of it ends.
    public private(set) var captions: [Caption]
    public var style: TextStyle
    /// The captions' centre, as a fraction of the frame.
    public var position: CGPoint
    /// Whether the preview leaves them out.
    public var isHidden: Bool

    public static let defaultStyle = BuiltInTextPreset.caption.style
    public static let defaultPosition = BuiltInTextPreset.caption.position

    public init(
        captions: [Caption] = [], style: TextStyle = CaptionTrack.defaultStyle, position: CGPoint = CaptionTrack.defaultPosition,
        isHidden: Bool = false
    ) {
        self.captions = []
        self.style = style
        self.position = position
        self.isHidden = isHidden
        insert(captions)
    }

    public var isEmpty: Bool { captions.isEmpty }

    public func caption(id: Caption.ID) -> Caption? {
        captions.first { $0.id == id }
    }

    /// The caption showing at a time.
    public func caption(at time: CMTime) -> Caption? {
        captions.first { $0.timelineRange.containsTime(time) }
    }

    // MARK: - Editing

    /// Puts captions in, each cut short where the next starts. Of captions
    /// starting together, the last is kept.
    public mutating func insert(_ new: [Caption]) {
        let start = Dictionary(new.map { ($0.timelineRange.start, $0) }, uniquingKeysWith: { $1 })
        let ids = Set(new.map(\.id))
        let kept = captions.filter { start[$0.timelineRange.start] == nil && !ids.contains($0.id) }
        captions = (kept + start.values).filter { $0.timelineRange.duration > .zero && $0.timelineRange.start >= .zero }
            .sorted { $0.timelineRange.start < $1.timelineRange.start }
        for index in captions.indices.dropLast() {
            let next = captions[index + 1].timelineRange.start
            if captions[index].timelineRange.end > next {
                captions[index].timelineRange = CMTimeRange(start: captions[index].timelineRange.start, end: next)
            }
        }
    }

    public mutating func remove(_ ids: Set<Caption.ID>) {
        captions.removeAll { ids.contains($0.id) }
    }

    public mutating func removeAll() {
        captions = []
    }

    public mutating func setText(_ text: String, of id: Caption.ID) {
        guard let index = captions.firstIndex(where: { $0.id == id }) else { return }
        captions[index].text = text
    }

    /// The time a caption can take up: from the end of the one before it to
    /// the start of the one after.
    public func room(for id: Caption.ID) -> (start: CMTime, end: CMTime?)? {
        guard let index = captions.firstIndex(where: { $0.id == id }) else { return nil }
        return (index > 0 ? captions[index - 1].timelineRange.end : .zero,
                index + 1 < captions.count ? captions[index + 1].timelineRange.start : nil)
    }

    /// Changes when a caption shows, kept between its neighbours and at
    /// least `minimum` long. A move, with the same length, stops at them;
    /// otherwise the edge that changed does.
    public mutating func setRange(_ range: CMTimeRange, of id: Caption.ID, minimum: CMTime) {
        guard let index = captions.firstIndex(where: { $0.id == id }), let room = room(for: id) else { return }
        let old = captions[index].timelineRange
        var start = range.start, end = range.end
        if range.duration == old.duration {
            if let limit = room.end, end > limit { start = limit - range.duration }
            start = max(start, room.start)
            end = start + range.duration
        } else if start != old.start {
            start = min(max(start, room.start), end - minimum)
        } else {
            end = max(end, start + minimum)
            if let limit = room.end { end = min(end, limit) }
        }
        captions[index].timelineRange = CMTimeRange(start: start, end: end)
    }

    /// Moves every caption's start and end, leaving out those left with no
    /// time between them.
    mutating func retime(_ time: (CMTime) -> CMTime) {
        captions = captions.compactMap { caption in
            var caption = caption
            let start = time(caption.timelineRange.start), end = time(caption.timelineRange.end)
            guard end > start else { return nil }
            caption.timelineRange = CMTimeRange(start: start, end: end)
            return caption
        }
    }

    // MARK: - Drawing

    /// A caption as the text clip that looks like it.
    public func clip(for caption: Caption) -> Clip {
        var clip = Clip(
            id: caption.id, content: .text(TextContent(caption.text, style: style)),
            sourceRange: CMTimeRange(start: .zero, duration: caption.timelineRange.duration), timelineStart: caption.timelineRange.start
        )
        clip.transform.position = Animatable(position)
        return clip
    }

    /// What the compositor draws over the frame at a time.
    func shownClip(at time: CMTime) -> Clip? {
        guard !isHidden, let caption = caption(at: time), !caption.text.isEmpty else { return nil }
        return clip(for: caption)
    }
}

extension CaptionTrack: Codable {
    private enum CodingKeys: String, CodingKey {
        case captions, style, position, isHidden
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            captions: try container.decodeIfPresent([Caption].self, forKey: .captions) ?? [],
            style: try container.decodeIfPresent(TextStyle.self, forKey: .style) ?? Self.defaultStyle,
            position: try container.decodeIfPresent(CGPoint.self, forKey: .position) ?? Self.defaultPosition,
            isHidden: try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(captions, forKey: .captions)
        try container.encode(style, forKey: .style)
        try container.encode(position, forKey: .position)
        if isHidden { try container.encode(isHidden, forKey: .isHidden) }
    }
}
