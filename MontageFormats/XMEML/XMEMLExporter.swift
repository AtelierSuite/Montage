import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine

/// Writes a project as Final Cut Pro 7 XML (`xmeml` version 4), which
/// Premiere Pro, DaVinci Resolve and most other editors read.
///
/// Each of Montage's tracks becomes a track. As in Final Cut 7, a video
/// track carries only pictures, so the sound of its clips goes out linked
/// on audio tracks after Montage's own, and stereo sound takes a pair of
/// tracks, a clip item for each channel.
///
/// Clip settings go out as the effects Final Cut 7 keeps them in: Basic
/// Motion, Opacity, Crop, Time Remap, Audio Levels and Audio Pan. Fades in
/// and out are keyframes of the level. What there's no place for is left
/// out, and listed by `ExportAudit`.
struct XMEMLExporter {
    let project: Project
    let name: String
    let mediaResolver: MediaResolver

    private var frameDuration: CMTime { project.settings.frameDuration }
    private static let ticksPerSecond: Int64 = 254_016_000_000

    // MARK: - What it writes

    /// The composite mode a blend mode goes out as, if Final Cut 7 has it.
    static func compositeMode(for mode: BlendMode) -> String? {
        compositeModes.first { $0.mode == mode }?.name
    }

    static func blendMode(for compositeMode: String) -> BlendMode? {
        compositeModes.first { $0.name == compositeMode.lowercased() }?.mode
    }

    private static let compositeModes: [(name: String, mode: BlendMode)] = [
        ("normal", .normal), ("add", .add), ("difference", .difference), ("multiply", .multiply), ("screen", .screen),
        ("overlay", .overlay), ("hardlight", .hardLight), ("softlight", .softLight), ("darken", .darken), ("lighten", .lighten),
    ]

    /// Whether an effect goes out as one: a blur, a mosaic, or one that
    /// came from Final Cut 7 XML in the first place.
    static func writes(_ effect: Effect) -> Bool {
        switch effect.kind {
        case .mosaic(let mosaic): mosaic.style != .checkerboard
        case .unsupported(let effect): effect.format == InterchangeFormat.xmeml.rawValue && effect.original != nil
        default: false
        }
    }

    /// How much of a transition the media at either side of its cut can
    /// play, in whole frames, as Final Cut 7 has nothing to show past the
    /// end of a clip's media; nil if that's none.
    static func span(of transition: PlacedTransition, in project: Project) -> (before: CMTime, after: CMTime)? {
        let frame = project.settings.frameDuration
        func whole(_ time: CMTime, limit: CMTime?) -> CMTime {
            let time = InterchangeTime.conformed(max(.zero, time), to: frame)
            guard let limit, limit < time else { return time }
            guard limit > .zero, let floored = InterchangeTime.frames(Int64((limit.seconds / frame.seconds).rounded(.down)), frameDuration: frame)
            else { return .zero }
            return floored
        }
        let (outgoing, incoming) = (transition.outgoing, transition.incoming)
        let head = isTimed(incoming, in: project) ? handles(of: incoming, in: project).before : nil
        let tail = isTimed(outgoing, in: project) ? handles(of: outgoing, in: project).after : nil
        let before = whole(transition.beforeCut, limit: head), after = whole(transition.afterCut, limit: tail)
        return before + after > .zero ? (before, after) : nil
    }

    private static func isTimed(_ clip: Clip, in project: Project) -> Bool {
        clip.content.hasSourceTime && clip.freezeTime == nil && project.mediaItem(id: clip.mediaID)?.kind != .image
    }

    /// How much more of the media there is before a clip as it plays, and
    /// after it, on the timeline; nil after media of a length not known.
    private static func handles(of clip: Clip, in project: Project) -> (before: CMTime, after: CMTime?) {
        let length = project.mediaItem(id: clip.mediaID)?.metadata.duration ?? .zero
        let first = clip.speed.timelineDuration(ofMedia: clip.sourceRange.start)
        let last = length > .zero ? clip.speed.timelineDuration(ofMedia: length - clip.sourceRange.end) : nil
        return clip.isReversed ? (max(last ?? .zero, .zero), first) : (first, last)
    }

    // MARK: - Document

    func document() -> Data {
        var writer = Writer()
        var videoTracks: [MarkupElement] = []
        var audioTracks: [MarkupElement] = []
        let videos = project.tracks.filter { $0.kind == .video }

        // Every clip item's name in the file, given first as linked ones
        // name each other.
        var companions: [(track: Track, clips: [Clip])] = []
        for track in videos {
            let sounding = track.clips.filter(playsOwnSound)
            if !sounding.isEmpty { companions.append((track, sounding)) }
        }
        let audios = project.tracks.filter { $0.kind == .audio }.map { (track: $0, clips: $0.clips.filter(isWritten)) }
        var rows: [Row] = videos.enumerated().map { index, track in
            Row(track: track, clips: track.clips.filter(isWritten), kind: .video, channel: 1, index: index + 1, isEnabled: !track.isHidden)
        }
        var audioIndex = 0
        for (track, clips) in audios + companions {
            let channels = clips.contains { channelCount(of: $0) > 1 } ? 2 : 1
            for channel in 1...channels {
                audioIndex += 1
                rows.append(Row(track: track, clips: clips.filter { channelCount(of: $0) >= channel }, kind: .audio, channel: channel,
                                index: audioIndex, isEnabled: !track.isMuted))
            }
        }
        for row in rows {
            for (position, clip) in row.clips.enumerated() {
                writer.items[clip.id, default: []].append(.init(
                    id: writer.nextItemID(), kind: row.kind, channel: row.channel, track: row.index, position: position + 1
                ))
            }
        }
        for row in rows {
            let element = trackElement(row, writer: &writer)
            if row.kind == .video { videoTracks.append(element) } else { audioTracks.append(element) }
        }

        let size = project.settings.renderSize
        let video = MarkupElement("video", children: [
            MarkupElement("format", children: [MarkupElement("samplecharacteristics", children: [
                rateElement(frameDuration), text("width", FCPXMLExporter.integer(size.width)), text("height", FCPXMLExporter.integer(size.height)),
                text("anamorphic", "FALSE"), text("pixelaspectratio", "square"), text("fielddominance", "none"),
            ])]),
        ] + videoTracks)
        let audio = MarkupElement("audio", children: [
            text("numOutputChannels", "2"),
            MarkupElement("format", children: [MarkupElement("samplecharacteristics", children: [
                text("depth", "16"), text("samplerate", "48000"),
            ])]),
        ] + audioTracks)
        let sequence = MarkupElement("sequence", [("id", "sequence-1")], children: [
            text("name", name), text("duration", String(frames(project.duration))), rateElement(frameDuration),
            timecodeElement(frame: 0, frameDuration: frameDuration, isDropFrame: false),
            MarkupElement("media", children: [video, audio]),
        ] + project.markers.map { marker in
            MarkupElement("marker", children: [
                text("name", marker.name), text("comment", ""), text("in", String(frames(marker.time))), text("out", "-1"),
            ])
        })
        let root = MarkupElement("xmeml", [("version", "4")], children: [sequence])
        return Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE xmeml>\n" + root.xmlString()).utf8)
    }

    private struct Row {
        var track: Track
        var clips: [Clip]
        var kind: Track.Kind
        /// Which of a stereo pair's channels it plays, for sound.
        var channel: Int
        /// Its place among the file's tracks of its kind, from 1.
        var index: Int
        var isEnabled: Bool
    }

    private struct Writer {
        struct Item {
            var id: String
            var kind: Track.Kind
            var channel: Int
            var track: Int
            var position: Int
        }

        /// The clip items each clip goes out as.
        var items: [Clip.ID: [Item]] = [:]
        private var itemCount = 0
        /// The files written out in full so far, by their media.
        var files: [MediaItem.ID: String] = [:]

        mutating func nextItemID() -> String {
            itemCount += 1
            return "clipitem-\(itemCount)"
        }
    }

    private func isWritten(_ clip: Clip) -> Bool {
        project.mediaItem(id: clip.mediaID) != nil
    }

    private func playsOwnSound(_ clip: Clip) -> Bool {
        guard let item = project.mediaItem(id: clip.mediaID), !clip.isAudioDetached else { return false }
        return item.kind != .image && item.metadata.hasAudio
    }

    private func channelCount(of clip: Clip) -> Int {
        project.mediaItem(id: clip.mediaID)?.metadata.audioChannelCount ?? 1
    }

    // MARK: - Tracks

    private func trackElement(_ row: Row, writer: inout Writer) -> MarkupElement {
        let transitions = project.placedTransitions(on: row.track).compactMap { placed in
            Self.span(of: placed, in: project).map { (placed, $0) }
        }
        var children: [MarkupElement] = []
        let written = Set(row.clips.map(\.id))
        for clip in row.clips {
            let into = transitions.first { $0.0.incoming.id == clip.id && written.contains($0.0.outgoing.id) }
            let outOf = transitions.first { $0.0.outgoing.id == clip.id && written.contains($0.0.incoming.id) }
            if let into { children.append(transitionElement(into.0, span: into.1, isAudio: row.kind == .audio)) }
            children.append(clipElement(clip, row: row, before: into?.1.before, after: outOf?.1.after, writer: &writer))
        }
        children += [text("enabled", bool(row.isEnabled)), text("locked", bool(row.track.isLocked))]
        if row.kind == .audio { children.append(text("outputchannelindex", String(row.channel))) }
        return MarkupElement("track", children: children)
    }

    private func transitionElement(_ placed: PlacedTransition, span: (before: CMTime, after: CMTime), isAudio: Bool) -> MarkupElement {
        let cut = frames(placed.cut), before = frames(span.before), after = frames(span.after)
        let alignment = before == 0 ? "start" : after == 0 ? "end" : "center"
        let ticks = Int64((span.before.seconds * Double(Self.ticksPerSecond)).rounded())
        let style = TransitionStyle(placed.transition)
        let effect: MarkupElement
        if isAudio {
            effect = MarkupElement("effect", children: [
                text("name", "Cross Fade ( 0dB)"), text("effectid", "KGAudioTransCrossFade0dB"), text("effecttype", "transition"),
                text("mediatype", "audio"), text("wipecode", "0"), text("wipeaccuracy", "100"), text("startratio", "0"),
                text("endratio", "1"), text("reverse", "FALSE"),
            ])
        } else {
            let wipe = style.wipeCode
            let id = switch style.kind {
            case .crossDissolve: "Cross Dissolve"
            case .fadeThroughBlack, .fadeThroughWhite: "Dip to Color Dissolve"
            case .wipe: "Edge Wipe"
            case .push, .slide: style.name
            }
            let isDip = style.kind == .fadeThroughBlack || style.kind == .fadeThroughWhite
            let level = style.kind == .fadeThroughWhite ? "255" : "0"
            effect = MarkupElement("effect", children: [
                text("name", wipe == nil ? style.name : id), text("effectid", id),
                text("effectcategory", wipe == nil ? "Dissolve" : "Wipe"), text("effecttype", "transition"), text("mediatype", "video"),
                text("wipecode", String(wipe?.code ?? 0)), text("wipeaccuracy", "100"), text("startratio", "0"), text("endratio", "1"),
                text("reverse", bool(wipe?.isReversed ?? false)),
            ] + (isDip ? [MarkupElement("parameter", children: [
                text("parameterid", "color"), text("name", "Color"),
                MarkupElement("value", children: [text("alpha", "255"), text("red", level), text("green", level), text("blue", level)]),
            ])] : []))
        }
        return MarkupElement("transitionitem", children: [
            text("start", String(cut - before)), text("end", String(cut + after)), text("alignment", alignment),
            text("cutPointTicks", String(ticks)), rateElement(frameDuration), effect,
        ])
    }

    // MARK: - Clips

    /// A clip, reaching under the transitions at its ends, where its start
    /// and end are written as -1.
    private func clipElement(_ clip: Clip, row: Row, before: CMTime?, after: CMTime?, writer: inout Writer) -> MarkupElement {
        guard let item = project.mediaItem(id: clip.mediaID), let written = writer.items[clip.id]?.first(where: {
            $0.kind == row.kind && $0.track == row.index
        }) else { return MarkupElement("clipitem") }
        let start = frames(clip.timelineStart), end = frames(clip.timelineRange.end)
        // At another speed, in and out are counted in the frames it plays.
        let sourceStart = if item.kind == .image {
            frames(before ?? .zero)
        } else if let freezeTime = clip.freezeTime {
            frames(max(freezeTime, before ?? .zero))
        } else {
            frames(Self.handles(of: clip, in: project).before)
        }
        let into = sourceStart - frames(before ?? .zero)
        let out = sourceStart + (end - start) + frames(after ?? .zero)
        let length = item.kind == .image ? out : max(out, frames(clip.speed.timelineDuration(ofMedia: item.metadata.duration)))

        var children: [MarkupElement] = [
            text("name", (item.name as NSString).deletingPathExtension), text("enabled", "TRUE"), text("duration", String(length)),
            rateElement(frameDuration), text("start", before == nil ? String(start) : "-1"), text("end", after == nil ? String(end) : "-1"),
            text("in", String(into)), text("out", String(out)),
        ]
        if row.kind == .video, clip.blendMode != .normal, let mode = Self.compositeMode(for: clip.blendMode) {
            children.append(text("compositemode", mode))
        }
        children.append(fileElement(for: item, writer: &writer))
        // Keyframes are timed as in and out are.
        let when: (CMTime) -> Int = { sourceStart + self.frames($0) }
        if item.kind != .image, clip.needsTimeMap {
            children.append(filter(timeRemap(clip, graph: speedGraph(of: clip, item: item, from: sourceStart, length: length))))
        } else if item.kind != .image, !clip.speed.isNormal {
            children.append(filter(timeRemap(clip)))
        }
        if row.kind == .video {
            children += pictureFilters(for: clip, item: item, when: when)
        } else {
            children += soundFilters(for: clip, when: when)
            children.append(MarkupElement("sourcetrack", children: [text("mediatype", "audio"), text("trackindex", String(row.channel))]))
        }
        let linked = writer.items[clip.id] ?? []
        if linked.count > 1 {
            children += linked.map { item in
                MarkupElement("link", children: [
                    text("linkclipref", item.id), text("mediatype", item.kind == .video ? "video" : "audio"),
                    text("trackindex", String(item.track)), text("clipindex", String(item.position)),
                ])
            }
        }
        return MarkupElement("clipitem", [("id", written.id)], children: children)
    }

    /// A file, in full the first time it's used and by its ID after that.
    private func fileElement(for item: MediaItem, writer: inout Writer) -> MarkupElement {
        if let id = writer.files[item.id] { return MarkupElement("file", [("id", id)]) }
        let id = "file-\(writer.files.count + 1)"
        writer.files[item.id] = id
        var metadata = item.metadata
        if item.kind == .video, !metadata.hasVideo { metadata.naturalSize = project.settings.renderSize }
        let rate = metadata.nominalFrameRate > 0 ? FCPXMLExporter.frameDuration(forRate: metadata.nominalFrameRate) : frameDuration
        let size = metadata.presentationSize
        var media: [MarkupElement] = []
        if item.kind != .audio, metadata.hasVideo {
            media.append(MarkupElement("video", children: [
                MarkupElement("samplecharacteristics", children: [
                    rateElement(rate), text("width", FCPXMLExporter.integer(size.width)), text("height", FCPXMLExporter.integer(size.height)),
                    text("anamorphic", "FALSE"), text("pixelaspectratio", "square"), text("fielddominance", "none"),
                ]),
            ]))
        }
        if metadata.hasAudio, item.kind != .image {
            media.append(MarkupElement("audio", children: [
                MarkupElement("samplecharacteristics", children: [
                    text("depth", "16"), text("samplerate", String(Int(metadata.audioSampleRate.rounded()))),
                ]),
                text("channelcount", String(metadata.audioChannelCount)),
            ]))
        }
        var children = [
            text("name", item.name), text("pathurl", url(for: item)), rateElement(rate),
            text("duration", String(item.kind == .image ? 1 : InterchangeTime.count(metadata.duration, frameDuration: rate))),
        ]
        if let timecode = metadata.timecode?.frames {
            children.append(timecodeElement(frame: Int(timecode.number), frameDuration: timecode.frameDuration, isDropFrame: timecode.isDropFrame))
        }
        return MarkupElement("file", [("id", id)], children: children + [MarkupElement("media", children: media)])
    }

    private func url(for item: MediaItem) -> String {
        if let url = mediaResolver.url(for: item) {
            return url.isFileURL ? "file://localhost" + url.path(percentEncoded: true) : url.absoluteString
        }
        let path = if case .package(let path) = item.location { path } else { item.name }
        return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
    }

    // MARK: - Filters

    private func pictureFilters(for clip: Clip, item: MediaItem, when: @escaping (CMTime) -> Int) -> [MarkupElement] {
        var filters: [MarkupElement] = []
        let transform = clip.transform
        let frame = project.settings.renderSize
        let known = item.metadata.presentationSize
        let media = known.width > 0 && known.height > 0 ? known : frame
        let across = media.width > 0 ? frame.width / media.width : 1, down = media.height > 0 ? frame.height / media.height : 1
        // Montage's pictures start fitted to the frame, Final Cut 7's at
        // their own size.
        let base = clip.fit == .fill ? max(across, down) : min(across, down)
        if transform != ClipTransform() || abs(base - 1) > 1e-9 {
            let center = transform.position
            let point: (CGPoint) -> [MarkupElement] = {
                [self.text("horiz", Self.decimal(($0.x - 0.5) * across)), self.text("vert", Self.decimal(($0.y - 0.5) * down))]
            }
            filters.append(filter(effect("Basic Motion", id: "basic", category: "motion", type: "motion", mediaType: "video", [
                number("scale", "Scale", transform.scale.mapped { $0 * base * 100 }, range: 0...1000, when: when),
                number("rotation", "Rotation", transform.rotation, range: -8640...8640, when: when),
                MarkupElement("parameter", children: [text("parameterid", "center"), text("name", "Center")]
                    + keyframes(center, when: when) { MarkupElement("value", children: point($0)) }),
            ])))
        }
        if clip.opacity != Animatable(1) {
            filters.append(filter(effect("Opacity", id: "opacity", category: "motion", type: "motion", mediaType: "video", [
                number("opacity", "opacity", clip.opacity.mapped { min(max($0, 0), 1) * 100 }, range: 0...100, when: when),
            ])))
        }
        let edges = [("left", clip.crop.left), ("right", clip.crop.right), ("top", clip.crop.top), ("bottom", clip.crop.bottom)]
        if edges.contains(where: { $0.1 != Animatable(0) }) {
            filters.append(filter(effect("Crop", id: "crop", category: "motion", type: "motion", mediaType: "video", edges.map {
                number($0.0, $0.0, $0.1.mapped { min(max($0, 0), 1) * 100 }, range: 0...100, when: when)
            })))
        }
        for effect in clip.effects where effect.kind.isVideo {
            if let element = effectFilter(effect, when: when) { filters.append(element) }
        }
        return filters
    }

    private func soundFilters(for clip: Clip, when: @escaping (CMTime) -> Int) -> [MarkupElement] {
        var filters: [MarkupElement] = []
        let level = Self.level(of: clip)
        if level != Animatable(1) {
            filters.append(filter(effect("Audio Levels", id: "audiolevels", category: "audiolevels", type: "audiolevels", mediaType: "audio", [
                number("level", "Level", level.mapped { min(max($0, 0), 3.98109) }, range: 0...3.98109, when: when),
            ])))
        }
        let pan = clip.effects.lazy.filter(\.isEnabled).compactMap { if case .pan(let pan) = $0.kind { pan.position } else { nil } }.first
        if let pan, pan != Animatable(0) {
            filters.append(filter(effect("Audio Pan", id: "audiopan", category: "audiopan", type: "audiopan", mediaType: "audio", [
                number("pan", "Pan", pan, range: -1...1, when: when),
            ])))
        }
        for effect in clip.effects where !effect.kind.isVideo {
            if let element = effectFilter(effect, when: when) { filters.append(element) }
        }
        return filters
    }

    /// The clip's volume, its gain effects and its fades as one level.
    static func level(of clip: Clip) -> Animatable<Double> {
        var level = clip.volume
        for effect in clip.effects where effect.isEnabled {
            guard case .gain(let gain) = effect.kind else { continue }
            let amount = gain.decibels.mapped { pow(10, $0 / 20) }
            if amount.isAnimated, !level.isAnimated {
                let constant = level.value
                level = amount.mapped { $0 * constant }
            } else {
                let constant = amount.value(at: .zero)
                level = level.mapped { $0 * constant }
            }
        }
        let duration = clip.duration
        let fadeIn = min(max(clip.audioFadeIn, .zero), duration), fadeOut = min(max(clip.audioFadeOut, .zero), duration - fadeIn)
        guard fadeIn > .zero || fadeOut > .zero else { return level }
        func fade(at time: CMTime) -> Double {
            let rise = fadeIn > .zero ? min(1, time.seconds / fadeIn.seconds) : 1
            let fall = fadeOut > .zero ? min(1, (duration - time).seconds / fadeOut.seconds) : 1
            return max(0, min(rise, fall))
        }
        var times = Set(level.keyframes.map(\.time).filter { .zero < $0 && $0 < duration } + [.zero, duration])
        if fadeIn > .zero { times.insert(fadeIn) }
        if fadeOut > .zero { times.insert(duration - fadeOut) }
        return Animatable(level.value, keyframes: times.map { Keyframe(time: $0, value: level.value(at: $0) * fade(at: $0)) })
    }

    private func effectFilter(_ effect: Effect, when: @escaping (CMTime) -> Int) -> MarkupElement? {
        guard Self.writes(effect) else { return nil }
        switch effect.kind {
        case .unsupported(let unsupported):
            return unsupported.original.flatMap { try? MarkupElement.parse(Data($0.utf8)) }
        case .mosaic(let mosaic) where mosaic.style == .blur:
            let width = project.settings.renderSize.width
            return filter(self.effect("Gaussian Blur", id: "Gaussian Blur", category: "Blur", type: "filter", mediaType: "video", [
                number("radius", "Radius", mosaic.scale.mapped { $0 * width }, range: 0...100, when: when),
            ]), isEnabled: effect.isEnabled)
        case .mosaic(let mosaic):
            let blocks = mosaic.scale.mapped { 1 / max($0, 0.0001) }
            let frame = project.settings.renderSize
            let aspect = frame.width > 0 ? frame.height / frame.width : 1
            return filter(self.effect("Mosaic", id: "Mosaic", category: "Stylize", type: "filter", mediaType: "video", [
                number("horizontalblocks", "Horizontal Blocks", blocks, range: 1...4000, when: when),
                number("verticalblocks", "Vertical Blocks", blocks.mapped { max(1, $0 * aspect) }, range: 1...4000, when: when),
            ]), isEnabled: effect.isEnabled)
        default:
            return nil
        }
    }

    /// The frame of the media shown at each frame counted as in and out are.
    private func speedGraph(of clip: Clip, item: MediaItem, from sourceStart: Int, length: Int) -> [(when: Int, value: Int)] {
        let mediaLength = item.metadata.duration
        var points = clip.timeMapPoints.map { (when: sourceStart + frames($0.offset), value: frames($0.media)) }
        if let first = points.first, first.when > 0 {
            points.insert((0, clip.isReversed ? max(frames(mediaLength), first.value) : clip.freezeTime == nil ? 0 : first.value), at: 0)
        }
        if let last = points.last, last.when < length {
            points.append((length, clip.isReversed ? 0 : clip.freezeTime == nil ? max(frames(mediaLength), last.value) : last.value))
        }
        var kept: [(when: Int, value: Int)] = []
        for point in points where kept.last.map({ $0.when < point.when }) ?? true { kept.append(point) }
        return kept
    }

    private func timeRemap(_ clip: Clip, graph: [(when: Int, value: Int)] = []) -> MarkupElement {
        let isStill = clip.freezeTime != nil
        let isVariable = isStill || clip.speedCurve != nil
        let graph = graph.isEmpty ? [] : [MarkupElement("parameter", children: [
            text("parameterid", "graphdict"), text("name", "graphdict"), text("valuemin", "0"),
            text("valuemax", String(graph.map(\.value).max() ?? 0)), text("value", "0"),
        ] + graph.map { MarkupElement("keyframe", children: [text("when", String($0.when)), text("value", String($0.value))]) }
            + [MarkupElement("interpolation", children: [text("name", "FCPCurve")])])]
        return effect("Time Remap", id: "timeremap", category: "motion", type: "motion", mediaType: "video", [
            MarkupElement("parameter", children: [
                text("parameterid", "variablespeed"), text("name", "variablespeed"), text("valuemin", "0"), text("valuemax", "1"),
                text("value", isVariable ? "1" : "0"),
            ]),
            MarkupElement("parameter", children: [
                text("parameterid", "speed"), text("name", "speed"), text("valuemin", "-100000"), text("valuemax", "100000"),
                text("value", isStill ? "0" : Self.decimal(clip.speed.rate * 100)),
            ]),
            MarkupElement("parameter", children: [text("parameterid", "reverse"), text("name", "reverse"), text("value", clip.isReversed ? "TRUE" : "FALSE")]),
            MarkupElement("parameter", children: [text("parameterid", "frameblending"), text("name", "frameblending"), text("value", "FALSE")]),
        ] + graph)
    }

    private func filter(_ effect: MarkupElement, isEnabled: Bool = true) -> MarkupElement {
        MarkupElement("filter", children: (isEnabled ? [] : [text("enabled", "FALSE")]) + [effect])
    }

    private func effect(
        _ name: String, id: String, category: String, type: String, mediaType: String, _ parameters: [MarkupElement]
    ) -> MarkupElement {
        MarkupElement("effect", children: [
            text("name", name), text("effectid", id), text("effectcategory", category), text("effecttype", type), text("mediatype", mediaType),
        ] + parameters)
    }

    private func number(
        _ id: String, _ name: String, _ value: Animatable<Double>, range: ClosedRange<Double>, when: (CMTime) -> Int
    ) -> MarkupElement {
        MarkupElement("parameter", children: [
            text("parameterid", id), text("name", name), text("valuemin", Self.decimal(range.lowerBound)),
            text("valuemax", Self.decimal(range.upperBound)),
        ] + keyframes(value, when: when) { text("value", Self.decimal($0)) })
    }

    /// A parameter's value, and its keyframes, one to a frame.
    private func keyframes<Value>(
        _ animatable: Animatable<Value>, when: (CMTime) -> Int, _ value: (Value) -> MarkupElement
    ) -> [MarkupElement] {
        var last: Int?
        return [value(animatable.value(at: .zero))] + animatable.keyframes.compactMap { keyframe in
            let time = when(keyframe.time)
            guard time >= 0, time != last else { return nil }
            last = time
            return MarkupElement("keyframe", children: [text("when", String(time)), value(keyframe.value)])
        }
    }

    // MARK: - Values

    private func frames(_ time: CMTime) -> Int {
        InterchangeTime.count(time, frameDuration: frameDuration)
    }

    private func text(_ name: String, _ value: String) -> MarkupElement {
        MarkupElement(name, text: value)
    }

    private func bool(_ value: Bool) -> String { value ? "TRUE" : "FALSE" }

    /// Final Cut 7 counts at a whole-number timebase, slowed for NTSC.
    private func rateElement(_ frameDuration: CMTime) -> MarkupElement {
        let rate = frameDuration.seconds > 0 ? 1 / frameDuration.seconds : 30
        let timebase = max(1, rate.rounded(.up))
        let isNTSC = abs(rate - timebase * 1000 / 1001) < 0.005 && abs(rate - timebase) > 0.005
        return MarkupElement("rate", children: [
            text("timebase", String(Int(isNTSC ? timebase : max(1, rate.rounded())))), text("ntsc", bool(isNTSC)),
        ])
    }

    private func timecodeElement(frame: Int, frameDuration: CMTime, isDropFrame: Bool) -> MarkupElement {
        let string = EDLTimecode(frameCount: frame, rate: EDLRate(frameDuration: frameDuration), dropFrame: isDropFrame)
            .string(dropFrame: isDropFrame)
        return MarkupElement("timecode", children: [
            rateElement(frameDuration), text("string", string), text("frame", String(frame)), text("displayformat", isDropFrame ? "DF" : "NDF"),
        ])
    }

    private static func decimal(_ value: Double) -> String { FCPXMLExporter.decimal(value) }
}

extension InterchangeTime {
    /// A time as the nearest count of frames.
    static func count(_ time: CMTime, frameDuration: CMTime) -> Int {
        guard time.isNumeric, frameDuration.isNumeric, frameDuration > .zero else { return 0 }
        return Int((time.seconds / frameDuration.seconds).rounded())
    }
}
