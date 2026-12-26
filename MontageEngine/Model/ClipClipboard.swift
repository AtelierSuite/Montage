import CoreMedia
import Foundation

/// Clips copied off the timeline, with what they need to be put back
/// elsewhere: where each was among the tracks of its kind, the transitions
/// between them, and their media.
public struct ClipClipboard: Equatable, Sendable, Codable {
    public struct Item: Equatable, Sendable, Codable {
        public var clip: Clip
        public var kind: Track.Kind
        public var trackID: Track.ID
        /// The track's place among the tracks of its kind, bottom video
        /// layer and top audio row first.
        public var place: Int
    }

    public var items: [Item]
    /// Transitions at cuts between the copied clips.
    public var transitions: [ClipTransition]
    /// The media the clips are made from.
    public var media: [MediaItem]
    /// Where the earliest of them started.
    public var start: CMTime
    /// Where the latest of them ended.
    public var end: CMTime

    public var duration: CMTime { end - start }

    /// The same clips made from other media items, with those items in
    /// place of the ones they replace.
    public func replacingMedia(_ replacements: [MediaItem.ID: MediaItem]) -> ClipClipboard {
        var copy = self
        copy.media = media.map { replacements[$0.id] ?? $0 }
        for index in copy.items.indices {
            switch copy.items[index].clip.content {
            case .media(let id): if let item = replacements[id] { copy.items[index].clip.content = .media(item.id) }
            case .image(let id): if let item = replacements[id] { copy.items[index].clip.content = .image(item.id) }
            case .text, .shape: break
            }
        }
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case items, transitions, media, start, end
    }

    public init(items: [Item], transitions: [ClipTransition], media: [MediaItem], start: CMTime, end: CMTime) {
        self.items = items
        self.transitions = transitions
        self.media = media
        self.start = start
        self.end = end
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decode([Item].self, forKey: .items)
        transitions = try container.decode([ClipTransition].self, forKey: .transitions)
        media = try container.decode([MediaItem].self, forKey: .media)
        start = try container.decode(CMTime.self, forKey: .start)
        end = try container.decode(CMTime.self, forKey: .end)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(items, forKey: .items)
        try container.encode(transitions, forKey: .transitions)
        try container.encode(media, forKey: .media)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
    }
}

/// What can be pasted from one clip onto others.
public struct ClipAttributes: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Video effects, such as colour correction.
    public static let videoEffects = ClipAttributes(rawValue: 1 << 0)
    /// Position, scale, rotation, fit, opacity and blend mode.
    public static let transform = ClipAttributes(rawValue: 1 << 1)
    /// Volume, fades and audio effects.
    public static let audio = ClipAttributes(rawValue: 1 << 2)
    /// Speed.
    public static let speed = ClipAttributes(rawValue: 1 << 3)

    public static let all: ClipAttributes = [.videoEffects, .transform, .audio, .speed]
}

extension Project {
    /// The clips, ready to paste. Nil if none of them is on the timeline.
    public func copyClips(_ ids: Set<Clip.ID>) -> ClipClipboard? {
        var items: [ClipClipboard.Item] = []
        for kind in [Track.Kind.video, .audio] {
            for (place, track) in tracks.filter({ $0.kind == kind }).enumerated() {
                items += track.clips.filter { ids.contains($0.id) }.map {
                    ClipClipboard.Item(clip: $0, kind: kind, trackID: track.id, place: place)
                }
            }
        }
        guard let start = items.map(\.clip.timelineStart).min(), let end = items.map(\.clip.timelineRange.end).max() else { return nil }
        let copied = Set(items.map(\.clip.id))
        let mediaIDs = Set(items.compactMap(\.clip.mediaID))
        return ClipClipboard(
            items: items,
            transitions: transitions.filter { copied.contains($0.outgoingClipID) && copied.contains($0.incomingClipID) },
            media: media.filter { mediaIDs.contains($0.id) }, start: start, end: end
        )
    }

    /// Puts copies of clips on the timeline, the earliest at `time` and the
    /// rest where they were relative to it, over whatever is there. Each
    /// goes on the track it came from if this project has it, else on the
    /// track at the same place among those of its kind, moved along by
    /// `trackOffsets`, with tracks added where there are too few. Locked
    /// tracks are passed over for new ones. Media the project doesn't have
    /// is added to its library. Returns the copies' IDs, as given in
    /// `newIDs` where it has them.
    @discardableResult
    public mutating func pasteClips(
        _ clipboard: ClipClipboard, at time: CMTime, trackOffsets: [Track.Kind: Int] = [:], newIDs: [Clip.ID: Clip.ID] = [:]
    ) -> [Clip.ID] {
        let offset = frames.nearest(max(time, .zero)) - clipboard.start
        let known = Set(media.map(\.id))
        media += clipboard.media.filter { !known.contains($0.id) }

        var ids: [Clip.ID: Clip.ID] = [:]
        var links: [UUID: UUID] = [:]
        var added: [Clip.ID] = []
        var newTracks: [Track.Kind: [Int: Track.ID]] = [:]
        for item in clipboard.items.sorted(by: { $0.clip.timelineStart < $1.clip.timelineStart }) {
            let ofKind = tracks.indices.filter { tracks[$0].kind == item.kind }
            let place = (ofKind.firstIndex { tracks[$0].id == item.trackID } ?? item.place) + (trackOffsets[item.kind] ?? 0)
            let index: Int
            if place >= 0, place < ofKind.count, !tracks[ofKind[place]].isLocked {
                index = ofKind[place]
            } else if let id = newTracks[item.kind]?[place], let existing = trackIndex(id: id) {
                index = existing
            } else {
                index = insertTrack(of: item.kind)
                newTracks[item.kind, default: [:]][place] = tracks[index].id
            }
            var clip = item.clip
            clip.id = newIDs[item.clip.id] ?? UUID()
            clip.timelineStart = max(clip.timelineStart + offset, .zero)
            clip.linkID = clip.linkID.map { link in links[link] ?? { links[link] = UUID(); return links[link]! }() }
            ids[item.clip.id] = clip.id
            clearRange(clip.timelineRange, onTrackAt: index)
            tracks[index].insert(clip)
            added.append(clip.id)
        }
        for transition in clipboard.transitions {
            guard let outgoing = ids[transition.outgoingClipID], let incoming = ids[transition.incomingClipID] else { continue }
            transitions.append(ClipTransition(
                kind: transition.kind, from: outgoing, to: incoming, beforeCut: transition.beforeCut, afterCut: transition.afterCut,
                direction: transition.direction
            ))
        }
        return added
    }

    /// Copies of clips straight after the last of them, on the same tracks.
    @discardableResult
    public mutating func duplicateClips(_ ids: Set<Clip.ID>) -> [Clip.ID] {
        guard let clipboard = copyClips(ids.filter { !isClipLocked($0) }) else { return [] }
        return pasteClips(clipboard, at: clipboard.end)
    }

    /// Gives clips some of another clip's settings. Effects are copied with
    /// new IDs, replacing those of the same sort the clips had.
    public mutating func pasteAttributes(_ attributes: ClipAttributes, from source: Clip, to ids: Set<Clip.ID>) {
        for index in tracks.indices where !tracks[index].isLocked {
            tracks[index].updateEach { clip in
                guard ids.contains(clip.id), clip.id != source.id else { return }
                if attributes.contains(.videoEffects) {
                    clip.effects = clip.effects.filter { !$0.kind.isVideo } + source.effects.filter(\.kind.isVideo).map(Self.copy)
                }
                if attributes.contains(.audio) {
                    clip.effects = clip.effects.filter(\.kind.isVideo) + source.effects.filter { !$0.kind.isVideo }.map(Self.copy)
                    clip.volume = source.volume
                    clip.audioFadeIn = source.audioFadeIn
                    clip.audioFadeOut = source.audioFadeOut
                }
                if attributes.contains(.transform) {
                    clip.transform = source.transform
                    clip.fit = source.fit
                    clip.opacity = source.opacity
                    clip.blendMode = source.blendMode
                    clip.kenBurns = source.kenBurns
                    clip.crop = source.crop
                }
            }
        }
        if attributes.contains(.speed) {
            for id in ids where id != source.id && canChangeSpeed(of: id) {
                setSpeed(source.speed, ofClip: id)
                updateClip(id) {
                    $0.speedCurve = source.speedCurve
                    $0.isReversed = source.isReversed
                }
            }
        }
    }

    private static func copy(_ effect: Effect) -> Effect {
        var effect = effect
        effect.id = UUID()
        return effect
    }
}
