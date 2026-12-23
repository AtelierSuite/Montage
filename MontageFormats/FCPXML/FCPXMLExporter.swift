import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine

/// Writes a project as FCPXML 1.11, which Final Cut Pro 10.6.6 and later
/// read.
///
/// Final Cut has no tracks, so the first video track becomes the primary
/// storyline, with gaps where it has none, running to the end of the
/// project. Every other track's clips are connected to it: video tracks on
/// lanes above, in order, and audio tracks on lanes below. Each connected
/// clip hangs off the storyline element it starts over, as do the
/// project's markers. Connected clips joined by dissolves go together in a
/// connected storyline, with the dissolves between them.
///
/// Times go onto the project's frames, as Final Cut expects cuts to.
struct FCPXMLExporter {
    static let version = "1.11"

    let project: Project
    let name: String
    let mediaResolver: MediaResolver

    private var frameDuration: CMTime { project.settings.frameDuration }
    static let hlgColorSpace = "9-18-9 (Rec. 2020 HLG)"

    func document() -> Data {
        var resources = Resources()
        let sequenceFormat = resources.add(format: [
            ("frameDuration", InterchangeTime.string(frameDuration)),
            ("width", Self.integer(project.settings.renderSize.width)),
            ("height", Self.integer(project.settings.renderSize.height)),
            ("colorSpace", project.settings.colorSpace.isHDR ? Self.hlgColorSpace : nil),
        ])
        let duration = conform(max(project.duration, project.captions.captions.last?.timelineRange.end ?? .zero))

        let videoTracks = project.tracks.filter { $0.kind == .video }
        let audioTracks = project.tracks.filter { $0.kind == .audio }
        let primary = videoTracks.first

        // The primary storyline, gaps and all, remembering where each element
        // is so connected clips can be hung off it.
        var spine: [SpineElement] = []
        var cursor = CMTime.zero
        for clip in primary?.clips ?? [] {
            let range = conformed(clip.timelineRange)
            guard range.duration > .zero, range.start >= cursor else { continue }
            if range.start > cursor { spine.append(.gap(CMTimeRange(start: cursor, end: range.start))) }
            spine.append(.clip(clip, range))
            cursor = range.end
        }
        if cursor < duration || spine.isEmpty {
            spine.append(.gap(CMTimeRange(start: cursor, end: max(duration, cursor))))
        }

        var elements = spine.map { element(for: $0, track: primary, resources: &resources) }
        let connected = videoTracks.dropFirst().enumerated().map { ($0.element, $0.offset + 1) }
            + audioTracks.enumerated().map { ($0.element, -($0.offset + 1)) }
        for (track, lane) in connected {
            let dissolves = project.placedTransitions(on: track)
            // A connected clip can't be a gap, so what goes out as gaps is
            // left out instead.
            var runs: [[(clip: Clip, range: CMTimeRange)]] = []
            for clip in track.clips where !Self.isLeftOut(clip) {
                let range = conformed(clip.timelineRange)
                guard range.duration > .zero else { continue }
                if let last = runs.last?.last, last.range.end == range.start,
                   dissolves.contains(where: { $0.outgoing.id == last.clip.id && $0.incoming.id == clip.id }) {
                    runs[runs.count - 1].append((clip, range))
                } else {
                    runs.append([(clip, range)])
                }
            }
            for run in runs {
                let first = run[0].range.start
                guard let index = spine.firstIndex(where: { $0.range.containsTime(first) }) else { continue }
                let offset = localStart(of: spine[index]) + (first - spine[index].range.start)
                let local: (CMTime) -> CMTime = { offset + ($0 - first) }
                if run.count == 1 {
                    var child = clipElement(run[0].clip, range: run[0].range, lane: lane, track: track, resources: &resources)
                    child.setOffset(offset)
                    elements[index].insertAnchored(child)
                    continue
                }
                // A connected storyline, timed in the time it hangs off.
                var children: [MarkupElement] = []
                for (position, item) in run.enumerated() {
                    var child = clipElement(item.clip, range: item.range, lane: nil, track: track, resources: &resources)
                    child.setOffset(local(item.range.start))
                    children.append(child)
                    guard position + 1 < run.count, let dissolve = dissolves.first(where: {
                        $0.outgoing.id == item.clip.id && $0.incoming.id == run[position + 1].clip.id
                    }) else { continue }
                    if let transition = transitionElement(dissolve, from: item.range, to: run[position + 1].range,
                                                          local: local, resources: &resources) {
                        children.append(transition)
                    }
                }
                elements[index].insertAnchored(MarkupElement("spine", [
                    ("lane", String(lane)), ("offset", InterchangeTime.string(offset)),
                ], children: children))
            }
        }
        // Captions are connected clips too, over every other lane.
        for caption in project.captions.captions {
            let range = conformed(caption.timelineRange)
            guard range.duration > .zero, !caption.text.isEmpty,
                  let index = spine.firstIndex(where: { $0.range.containsTime(range.start) }) else { continue }
            var child = captionElement(caption, range: range, lane: max(videoTracks.count, 1), resources: &resources)
            child.setOffset(localStart(of: spine[index]) + (range.start - spine[index].range.start))
            elements[index].insertAnchored(child)
        }
        // Final Cut's markers belong to clips, so the timeline's go on the
        // primary storyline's element under each, after what's connected
        // to it. One at the very end goes on the last frame.
        for marker in project.markers {
            let time = min(max(conform(marker.time), .zero), max(.zero, cursor - frameDuration))
            guard let index = spine.lastIndex(where: { $0.range.start <= time }) else { continue }
            let start = localStart(of: spine[index]) + (time - spine[index].range.start)
            elements[index].insertAnchored(MarkupElement("marker", [
                ("start", InterchangeTime.string(start)), ("duration", InterchangeTime.string(frameDuration)),
                ("value", marker.name),
            ]))
        }
        for index in elements.indices { elements[index].removeAnchorMarkers() }

        // Dissolves between clips that meet on the primary storyline, laid
        // over the cut as Final Cut lays them, the clips left end to end.
        let dissolves = primary.map { project.placedTransitions(on: $0) } ?? []
        var storyline: [MarkupElement] = []
        for (index, element) in elements.enumerated() {
            storyline.append(element)
            guard index + 1 < spine.count, case .clip(let outgoing, let range) = spine[index],
                  case .clip(let incoming, let next) = spine[index + 1], range.end == next.start,
                  !Self.isLeftOut(outgoing), !Self.isLeftOut(incoming),
                  let dissolve = dissolves.first(where: { $0.outgoing.id == outgoing.id && $0.incoming.id == incoming.id }),
                  let transition = transitionElement(dissolve, from: range, to: next, local: { $0 }, resources: &resources)
            else { continue }
            storyline.append(transition)
        }

        let sequence = MarkupElement("sequence", [
            ("format", sequenceFormat), ("duration", InterchangeTime.string(duration)), ("tcStart", "0s"),
            ("tcFormat", "NDF"), ("audioLayout", "stereo"), ("audioRate", "48k"),
        ], children: [MarkupElement("spine", children: storyline)])
        let root = MarkupElement("fcpxml", [("version", Self.version)], children: [
            MarkupElement("resources", children: resources.elements),
            MarkupElement("library", children: [
                MarkupElement("event", [("name", name)], children: [
                    MarkupElement("project", [("name", name)], children: [sequence]),
                ]),
            ]),
        ])
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE fcpxml>\n\n" + root.xmlString()
        return Data(xml.utf8)
    }

    // MARK: - Storyline

    /// A dissolve laid over the cut between two clips that meet, timed by
    /// `local` in the storyline it's in; nil if it's too short to show.
    private func transitionElement(
        _ dissolve: PlacedTransition, from range: CMTimeRange, to next: CMTimeRange,
        local: (CMTime) -> CMTime, resources: inout Resources
    ) -> MarkupElement? {
        let start = max(conform(range.end - dissolve.beforeCut), range.start)
        let end = min(conform(range.end + dissolve.afterCut), next.end)
        guard end > start else { return nil }
        let effect = FCPXMLTransitionEffect(TransitionStyle(dissolve.transition))
        let ref = resources.add(effect: effect.name, uid: effect.uid)
        return MarkupElement("transition", [
            ("name", effect.name), ("offset", InterchangeTime.string(local(start))),
            ("duration", InterchangeTime.string(end - start)),
        ], children: [
            MarkupElement("filter-video", [("ref", ref), ("name", effect.name)], children: effect.parameters.map {
                MarkupElement("param", [("name", $0.name), ("key", $0.key), ("value", $0.value)])
            }),
        ])
    }

    private enum SpineElement {
        case gap(CMTimeRange)
        case clip(Clip, CMTimeRange)

        var range: CMTimeRange {
            switch self {
            case .gap(let range), .clip(_, let range): range
            }
        }
    }

    /// A storyline element's own local time at its start, as its `start`
    /// is written: a still image's, and a gap's, is zero.
    private func localStart(of element: SpineElement) -> CMTime {
        guard case .clip(let clip, _) = element, let item = project.mediaItem(id: clip.mediaID),
              item.kind != .image else { return .zero }
        return conform(clip.sourceRange.start)
    }

    private func element(for spineElement: SpineElement, track: Track?, resources: inout Resources) -> MarkupElement {
        switch spineElement {
        case .gap(let range):
            return MarkupElement("gap", [
                ("name", "Gap"), ("offset", InterchangeTime.string(range.start)), ("start", "0s"),
                ("duration", InterchangeTime.string(range.duration)),
            ])
        case .clip(let clip, let range):
            return clipElement(clip, range: range, lane: nil, track: track, resources: &resources)
        }
    }

    /// Whether a clip has nothing FCPXML can hold: a shape, or text with no
    /// words, which Final Cut would fill with its title's own. These go out
    /// as gaps, and are reported by `ExportAudit`.
    static func isLeftOut(_ clip: Clip) -> Bool {
        switch clip.content {
        case .shape: true
        case .text(let text): text.string.isEmpty
        case .media, .image: false
        }
    }

    /// A clip, as an asset clip, a video element for a still image, or a
    /// title for text. What `isLeftOut` goes out as a gap. A hidden track's
    /// pictures are turned off, keeping only their sound, and a muted
    /// track's sound is silenced.
    private func clipElement(_ clip: Clip, range: CMTimeRange, lane: Int?, track: Track?, resources: inout Resources) -> MarkupElement {
        let isHidden = track?.isHidden ?? false, isMuted = track?.isMuted ?? false
        if case .text(let text) = clip.content, !Self.isLeftOut(clip) {
            var title = titleElement(clip, text: text, range: range, lane: lane, resources: &resources)
            if isHidden { title.attributes.append(("enabled", "0")) }
            return title
        }
        guard let item = project.mediaItem(id: clip.mediaID) else {
            return MarkupElement("gap", [("offset", InterchangeTime.string(range.start)),
                                         ("duration", InterchangeTime.string(range.duration))])
        }
        let asset = resources.add(asset: item, url: url(for: item), extent: usedExtent(of: item), settings: project.settings)
        let start = item.kind == .image ? .zero : conform(clip.sourceRange.start)
        let isImage = item.kind == .image
        let isAudioTrack = track?.kind == .audio
        var sourceEnable: String?
        var isEnabled = true
        if !isImage && item.kind != .audio {
            if isAudioTrack {
                sourceEnable = "audio"
            } else if isHidden {
                if clip.isAudioDetached || !item.metadata.hasAudio { isEnabled = false } else { sourceEnable = "audio" }
            } else if clip.isAudioDetached && item.metadata.hasAudio {
                sourceEnable = "video"
            }
        } else if isImage && isHidden {
            isEnabled = false
        }

        var attributes: [(String, String?)] = [
            ("ref", asset), ("offset", InterchangeTime.string(range.start)), ("name", (item.name as NSString).deletingPathExtension),
            ("start", InterchangeTime.string(start)), ("duration", InterchangeTime.string(range.duration)),
            ("lane", lane.map(String.init)),
        ]
        if !isImage {
            attributes.append(("srcEnable", sourceEnable))
            attributes.append(("tcFormat", "NDF"))
        }
        if !isEnabled { attributes.append(("enabled", "0")) }

        // Keyframes are timed in the element's local time, from `start`.
        let local: (CMTime) -> CMTime = { start + $0 }
        var children: [MarkupElement] = []
        if !isImage && clip.needsTimeMap {
            children.append(MarkupElement("timeMap", [("preservesPitch", clip.preservesPitch ? nil : "0")], children: clip.timeMapPoints.map {
                let time = CMTimeConvertScale(start + $0.offset, timescale: 720_000, method: .roundHalfAwayFromZero)
                let value = CMTimeConvertScale($0.media, timescale: 720_000, method: .roundHalfAwayFromZero)
                return MarkupElement("timept", [("time", InterchangeTime.string(time)), ("value", InterchangeTime.string(value)), ("interp", "linear")])
            }))
        } else if !isImage && !clip.speed.isNormal {
            // A constant speed, as Final Cut writes one: from the clip's
            // local time, which runs with the timeline, to its media's.
            children.append(MarkupElement("timeMap", [("preservesPitch", clip.preservesPitch ? nil : "0")], children: [
                MarkupElement("timept", [("time", InterchangeTime.string(start)), ("value", InterchangeTime.string(start)),
                                         ("interp", "linear")]),
                MarkupElement("timept", [("time", InterchangeTime.string(start + range.duration)),
                                         ("value", InterchangeTime.string(start + clip.speed.mediaDuration(ofTimeline: range.duration))),
                                         ("interp", "linear")]),
            ]))
        }
        if !isAudioTrack && item.kind != .audio && sourceEnable != "audio" {
            if let crop = cropElement(clip.crop, of: item, local: local) { children.append(crop) }
            if clip.fit == .fill { children.append(MarkupElement("adjust-conform", [("type", "fill")])) }
            let stretch = clip.fit == .stretch ? stretchFactors(of: item) : nil
            if let transform = transformElement(clip.transform, stretch: stretch, local: local) { children.append(transform) }
            if let blend = blendElement(clip, local: local) { children.append(blend) }
        }
        if !isImage && sourceEnable != "video" && isMuted {
            children.append(MarkupElement("adjust-volume", [("amount", Self.decibels(0))]))
        } else if !isImage && sourceEnable != "video" {
            let gains = clip.effects.filter(\.isEnabled).compactMap { effect -> Animatable<Double>? in
                if case .gain(let gain) = effect.kind { gain.decibels } else { nil }
            }
            // One changing gain can be the level's keyframes, where the volume holds still.
            let moving = clip.volume.isAnimated ? nil : gains.firstIndex(where: \.isAnimated)
            let gain = gains.enumerated().filter { $0.offset != moving }.reduce(0) { $0 + $1.element.value(at: .zero) }
            let fades = fadeElements(of: clip)
            if clip.volume.isAnimated || clip.volume.value != 1 || gain != 0 || moving != nil || !fades.isEmpty {
                var level = if let moving {
                    param("amount", gains[moving], local: local) { Self.decibels(clip.volume.value, plus: gain + $0) }
                } else {
                    param("amount", clip.volume, local: local) { Self.decibels($0, plus: gain) }
                }
                if !fades.isEmpty {
                    if level.isEmpty { level = [MarkupElement("param", [("name", "amount")])] }
                    level[0].children = fades + level[0].children
                }
                children.append(MarkupElement("adjust-volume", [("amount", Self.decibels(clip.volume.value, plus: gain + (moving.map { gains[$0].value(at: .zero) } ?? 0)))],
                                              children: level))
            }
            if let pan = clip.effects.lazy.filter(\.isEnabled).compactMap({ effect -> Pan? in
                if case .pan(let pan) = effect.kind { pan } else { nil }
            }).first {
                children.append(MarkupElement("adjust-panner", [("amount", Self.decimal(pan.position.value * 100))],
                                              children: param("amount", pan.position, local: local) { Self.decimal($0 * 100) }))
            }
        }
        // Connected clips go here, between the settings and the effects.
        children.append(MarkupElement(Self.anchorMarker))
        let filters = clip.effects.compactMap { filterElement(for: $0, local: local, resources: &resources) }
        children += filters.filter { $0.name != "filter-audio" } + filters.filter { $0.name == "filter-audio" }

        return MarkupElement(isImage ? "video" : "asset-clip", attributes, children: children)
    }

    /// A text clip as an instance of Final Cut's Basic Title, with its words,
    /// their formatting, its transform, opacity and video effects, and
    /// Montage's own text in its metadata.
    private func titleElement(_ clip: Clip, text: TextContent, range: CMTimeRange, lane: Int?, resources: inout Resources) -> MarkupElement {
        let effect = resources.add(effect: FCPXMLTitles.basicTitleName, uid: FCPXMLTitles.basicTitleUID)
        let words = FCPXMLTitles.textElements(for: text) { resources.nextTextStyleID() }
        let name = text.string.split(whereSeparator: \.isNewline).first.map(String.init) ?? FCPXMLTitles.basicTitleName
        let attributes: [(String, String?)] = [
            ("ref", effect), ("offset", InterchangeTime.string(range.start)), ("name", name), ("start", "0s"),
            ("duration", InterchangeTime.string(range.duration)), ("lane", lane.map(String.init)),
        ]
        // A title's local time starts at zero, as its keyframes do.
        let local: (CMTime) -> CMTime = { $0 }
        var children = [words.text]
        children += words.definitions
        if let transform = transformElement(clip.transform, local: local) { children.append(transform) }
        if let blend = blendElement(clip, local: local) { children.append(blend) }
        children.append(MarkupElement(Self.anchorMarker))
        children += clip.effects.filter(\.kind.isVideo).compactMap { filterElement(for: $0, local: local, resources: &resources) }
        if let metadata = FCPXMLTitles.metadata(for: text) { children.append(metadata) }
        return MarkupElement("title", attributes, children: children)
    }

    private func captionElement(_ caption: Caption, range: CMTimeRange, lane: Int, resources: inout Resources) -> MarkupElement {
        let id = resources.nextTextStyleID()
        return MarkupElement("caption", [
            ("lane", String(lane)), ("name", caption.text.split(whereSeparator: \.isNewline).joined(separator: " ")),
            ("start", "3600s"), ("duration", InterchangeTime.string(range.duration)), ("role", "SRT?captionFormat=SRT.en"),
        ], children: [
            MarkupElement("text", [("placement", "bottom")], children: [
                MarkupElement("text-style", [("ref", id)], text: caption.text),
            ]),
            MarkupElement("text-style-def", [("id", id)], children: [
                MarkupElement("text-style", [
                    ("font", ".AppleSystemUIFont"), ("fontSize", "13"), ("fontFace", "Regular"), ("fontColor", "1 1 1 1"),
                    ("backgroundColor", "0 0 0 1"),
                ]),
            ]),
        ])
    }

    /// Where connected clips go among a clip's children; taken out once
    /// they're in.
    static let anchorMarker = "montage-anchors"

    /// The clip's opacity and blend mode, by the names `BlendMode` gives
    /// them, as Final Cut's are; nil if they're as a clip's start.
    private func blendElement(_ clip: Clip, local: @escaping (CMTime) -> CMTime) -> MarkupElement? {
        guard clip.opacity.isAnimated || clip.opacity.value != 1 || clip.blendMode != .normal else { return nil }
        return MarkupElement("adjust-blend", [
            ("amount", Self.decimal(clip.opacity.value)), ("mode", clip.blendMode == .normal ? nil : clip.blendMode.rawValue),
        ], children: param("amount", clip.opacity, local: local) { Self.decimal($0) })
    }

    /// The clip's fades, straight ramps as Montage's are, kept within it.
    private func fadeElements(of clip: Clip) -> [MarkupElement] {
        let fadeIn = min(max(clip.audioFadeIn, .zero), clip.duration)
        let fadeOut = min(max(clip.audioFadeOut, .zero), clip.duration - fadeIn)
        return [("fadeIn", fadeIn), ("fadeOut", fadeOut)].filter { $0.1 > .zero }.map { name, duration in
            MarkupElement(name, [("type", "linear"), ("duration", InterchangeTime.string(duration))])
        }
    }

    /// The clip's crop as Final Cut's trim, each edge in hundredths of the
    /// picture's height; nil if nothing's cut away.
    private func cropElement(_ crop: ClipCrop, of item: MediaItem, local: @escaping (CMTime) -> CMTime) -> MarkupElement? {
        let edges = [("left", crop.left), ("top", crop.top), ("right", crop.right), ("bottom", crop.bottom)]
        guard edges.contains(where: { $0.1.isAnimated || $0.1.value != 0 }) else { return nil }
        let aspect = item.metadata.aspectRatio(or: project.settings.renderSize)
        func written(_ name: String) -> (Double) -> String {
            { Self.decimal(min(max($0, 0), 1) * 100 * (name == "left" || name == "right" ? aspect : 1)) }
        }
        return MarkupElement("adjust-crop", [("mode", "trim")], children: [
            MarkupElement("trim-rect", edges.map { ($0.0, written($0.0)($0.1.value)) },
                          children: edges.flatMap { param($0.0, $0.1, local: local, written($0.0)) }),
        ])
    }

    /// How much more a stretched picture is scaled across and down than one
    /// fitted to the frame, which is how Final Cut stretches one; nil when
    /// the media's size isn't known.
    private func stretchFactors(of item: MediaItem) -> CGSize? {
        let media = item.metadata.presentationSize, frame = project.settings.renderSize
        guard media.width > 0, media.height > 0, frame.width > 0, frame.height > 0 else { return nil }
        let across = frame.width / media.width, down = frame.height / media.height
        let fit = min(across, down)
        return CGSize(width: across / fit, height: down / fit)
    }

    private func transformElement(
        _ transform: ClipTransform, stretch: CGSize? = nil, local: @escaping (CMTime) -> CMTime
    ) -> MarkupElement? {
        guard transform != ClipTransform() || (stretch.map { $0 != CGSize(width: 1, height: 1) } ?? false) else { return nil }
        let size = project.settings.renderSize
        let aspect = size.height > 0 ? size.width / size.height : 16 / 9
        func position(_ point: CGPoint) -> String {
            "\(Self.decimal((point.x - 0.5) * 100 * aspect)) \(Self.decimal((0.5 - point.y) * 100))"
        }
        let factors = stretch ?? CGSize(width: 1, height: 1)
        let scale: (Double) -> String = { "\(Self.decimal($0 * factors.width)) \(Self.decimal($0 * factors.height))" }
        let rotation: (Double) -> String = { Self.decimal($0 == 0 ? 0 : -$0) }
        return MarkupElement("adjust-transform", [
            ("position", position(transform.position.value)), ("scale", scale(transform.scale.value)),
            ("rotation", rotation(transform.rotation.value)),
        ], children: param("position", transform.position, local: local, position)
            + param("scale", transform.scale, local: local, scale)
            + param("rotation", transform.rotation, local: local, rotation))
    }

    /// A setting's keyframes, as a `param` holding them; nothing if it has
    /// none.
    private func param<Value>(
        _ name: String, _ animatable: Animatable<Value>, local: (CMTime) -> CMTime, _ format: (Value) -> String
    ) -> [MarkupElement] {
        guard animatable.isAnimated else { return [] }
        let keyframes = animatable.keyframes.map { keyframe in
            MarkupElement("keyframe", [
                ("time", InterchangeTime.string(local(keyframe.time))), ("value", format(keyframe.value)),
                ("interp", Self.interp(keyframe.interpolation)),
            ])
        }
        return [MarkupElement("param", [("name", name)], children: [MarkupElement("keyframeAnimation", children: keyframes)])]
    }

    static func interp(_ interpolation: Interpolation) -> String? {
        switch interpolation {
        case .linear, .hold: nil
        case .easeIn: "easeIn"
        case .easeOut: "easeOut"
        case .easeInOut: "ease"
        // Final Cut has no curves of its own, so a curve goes out as the
        // easing it's closest to: slow to start where its first handle sits
        // under the straight line, slow to end where its second sits over it.
        case .bezier(let curve):
            switch (curve.y1 < curve.x1, curve.y2 > curve.x2) {
            case (true, true): "ease"
            case (true, false): "easeIn"
            case (false, true): "easeOut"
            case (false, false): nil
            }
        }
    }

    // MARK: - Effects

    /// An effect as a Final Cut filter: its built-in blur and pixellate for a
    /// mosaic, its Color Adjustments for colour correction, an effect
    /// brought from Final Cut as it was, and Montage's own for the rest, which Final Cut lists as missing but which come back
    /// into Montage whole. Gain and pan are clip settings in Final Cut, and
    /// effects from other formats are left out.
    private func filterElement(for effect: Effect, local: @escaping (CMTime) -> CMTime, resources: inout Resources) -> MarkupElement? {
        let enabled = effect.isEnabled ? nil : "0"
        switch effect.kind {
        case .gain, .pan:
            return nil
        case .unsupported(let unsupported):
            guard unsupported.format == InterchangeFormat.fcpxml.rawValue, let original = unsupported.original,
                  var filter = try? MarkupElement.parse(Data(original.utf8)) else { return nil }
            let ref = resources.add(effect: unsupported.name, uid: unsupported.identifier)
            // Kept as Final Cut wrote it, under this file's ID for the effect.
            filter.rewriteReferences(to: ref)
            return filter
        case .mosaic(let mosaic) where mosaic.style != .checkerboard:
            let isBlur = mosaic.style == .blur
            let ref = resources.add(
                effect: isBlur ? "Gaussian Blur" : "Pixellate",
                uid: isBlur ? EffectMapping.fcpGaussianBlurUID : EffectMapping.fcpPixellateUID
            )
            let width = project.settings.renderSize.width
            let written = { EffectMapping.fcpAmount(for: mosaic.style, scale: $0, frameWidth: width) }
            let amount = MarkupElement("param", [("name", "Amount"), ("value", Self.decimal(written(mosaic.scale.value)))],
                                       children: param("Amount", mosaic.scale, local: local) { Self.decimal(written($0)) }
                                           .first?.children ?? [])
            // Final Cut has no mask to match, so Montage's own copy carries it.
            let data = effect.mask == nil ? nil : EffectMapping.montageData(for: effect)
                .map { MarkupElement("data", [("key", EffectMapping.montageDataKey)], text: $0) }
            return MarkupElement("filter-video", [("ref", ref), ("name", isBlur ? "Gaussian Blur" : "Pixellate"), ("enabled", enabled)],
                                 children: [data].compactMap { $0 } + [amount])
        case .colorCorrection(let correction):
            // Final Cut's Color Adjustments, with the sliders it shares with
            // Montage, and Montage's own correction beside them for the rest.
            let ref = resources.add(effect: "Color Adjustments", uid: EffectMapping.fcpColorAdjustmentsUID)
            var children = [MarkupElement("data", [("key", "effectConfig")], text: EffectMapping.fcpColorAdjustmentsConfig)]
            if let data = EffectMapping.montageData(for: effect) {
                children.append(MarkupElement("data", [("key", EffectMapping.montageDataKey)], text: data))
            }
            children += EffectMapping.fcpColorAdjustments(for: correction).map { slider in
                MarkupElement("param", [("name", slider.name), ("key", slider.key), ("value", Self.decimal(slider.value.value))],
                              children: param(slider.name, slider.value, local: local) { Self.decimal($0) }.first?.children ?? [])
            }
            return MarkupElement("filter-video", [("ref", ref), ("name", "Color Adjustments"), ("enabled", enabled)],
                                 children: children)
        default:
            guard let data = EffectMapping.montageData(for: effect) else { return nil }
            let type = Self.typeName(effect.kind)
            let ref = resources.add(effect: "Montage \(type)", uid: EffectMapping.montageUIDPrefix + type)
            return MarkupElement(effect.kind.isVideo ? "filter-video" : "filter-audio",
                                 [("ref", ref), ("name", "Montage \(type)"), ("enabled", enabled)],
                                 children: [MarkupElement("data", [("key", "effectConfig")], text: data)])
        }
    }

    private static func typeName(_ kind: Effect.Kind) -> String {
        let data = (try? JSONEncoder().encode(kind)) ?? Data()
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return object?["type"] as? String ?? "effect"
    }

    // MARK: - Media

    /// The file Final Cut should find the media at: where it is, or failing
    /// that its place in the project's package, relative to the project.
    private func url(for item: MediaItem) -> String {
        if let url = mediaResolver.url(for: item) { return url.absoluteString }
        if case .package(let path) = item.location {
            return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        }
        return item.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? item.name
    }

    private struct Resources {
        private(set) var elements: [MarkupElement] = []
        private var assets: [MediaItem.ID: String] = [:]
        private var effects: [String: String] = [:]
        private var formats: [String: String] = [:]
        private var textStyleCount = 0

        private mutating func nextID() -> String { "r\(elements.count + 1)" }

        /// A new ID for a title's text style, which the whole document's
        /// titles share.
        mutating func nextTextStyleID() -> String {
            textStyleCount += 1
            return "ts\(textStyleCount)"
        }

        mutating func add(format attributes: [(String, String?)]) -> String {
            let key = attributes.map { "\($0.0)=\($0.1 ?? "")" }.joined(separator: ",")
            if let id = formats[key] { return id }
            let id = nextID()
            elements.append(MarkupElement("format", [("id", id)] + attributes))
            formats[key] = id
            return id
        }

        mutating func add(effect name: String, uid: String) -> String {
            if let id = effects[uid] { return id }
            let id = nextID()
            elements.append(MarkupElement("effect", [("id", id), ("name", name), ("uid", uid)]))
            effects[uid] = id
            return id
        }

        /// An asset for a media item. Media that wasn't probed, such as
        /// media that's missing, is given as long as its clips reach
        /// (`extent`) and the project's frame, as Final Cut rejects clips
        /// past the end of their asset.
        mutating func add(asset item: MediaItem, url: String, extent: CMTime, settings: ProjectSettings) -> String {
            if let id = assets[item.id] { return id }
            var metadata = item.metadata
            if item.kind == .video, !metadata.hasVideo { metadata.naturalSize = settings.renderSize }
            let size = metadata.presentationSize
            var format: String?
            if metadata.hasVideo {
                format = add(format: [
                    ("frameDuration", item.kind == .image ? nil : InterchangeTime.string(metadata.nominalFrameRate > 0
                        ? FCPXMLExporter.frameDuration(forRate: metadata.nominalFrameRate) : settings.frameDuration)),
                    ("width", FCPXMLExporter.integer(size.width)), ("height", FCPXMLExporter.integer(size.height)),
                    ("colorSpace", metadata.isHDR ? FCPXMLExporter.hlgColorSpace : nil),
                ])
            }
            let id = nextID()
            let hasAudio = metadata.hasAudio && item.kind != .image
            elements.append(MarkupElement("asset", [
                ("id", id), ("name", (item.name as NSString).deletingPathExtension), ("start", "0s"),
                ("duration", InterchangeTime.string(item.kind == .image ? metadata.duration : max(metadata.duration, extent))),
                ("hasVideo", metadata.hasVideo ? "1" : nil), ("format", format),
                ("hasAudio", hasAudio ? "1" : nil), ("audioSources", hasAudio ? "1" : nil),
                ("audioChannels", hasAudio ? String(metadata.audioChannelCount) : nil),
                ("audioRate", hasAudio ? Self.integer(metadata.audioSampleRate) : nil),
            ], children: [MarkupElement("media-rep", [("kind", "original-media"), ("src", url)])]))
            assets[item.id] = id
            return id
        }

        private static func integer(_ value: Double) -> String { String(Int(value.rounded())) }
    }

    // MARK: - Values

    /// A frame rate as the frame length Final Cut names it by: NTSC rates
    /// as thousand-and-first fractions.
    static func frameDuration(forRate rate: Double) -> CMTime {
        let rounded = rate.rounded()
        if abs(rate - rounded * 1000 / 1001) < 0.005 && abs(rate - rounded) > 0.005 {
            return InterchangeTime.time(1001, over: Int64(rounded) * 1000)
        }
        return InterchangeTime.time(1, over: max(1, Int64(rounded)))
    }

    /// How far into an item's media its clips reach.
    private func usedExtent(of item: MediaItem) -> CMTime {
        project.tracks.flatMap(\.clips).filter { $0.mediaID == item.id }
            .map { conform($0.sourceRange.start) + conform($0.sourceRange.duration) }.max() ?? .zero
    }

    private func conform(_ time: CMTime) -> CMTime {
        InterchangeTime.conformed(time, to: frameDuration)
    }

    private func conformed(_ range: CMTimeRange) -> CMTimeRange {
        CMTimeRange(start: conform(range.start), end: conform(range.end))
    }

    static func integer(_ value: CGFloat) -> String { String(Int(value.rounded())) }

    /// A number without trailing zeros, to a millionth.
    static func decimal(_ value: Double) -> String {
        let rounded = (value * 1_000_000).rounded() / 1_000_000
        if rounded == rounded.rounded() && abs(rounded) < 1e15 { return String(Int64(rounded)) }
        return String(format: "%.6f", rounded).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    }

    /// A level as Final Cut's decibels, with silence as its lowest level.
    static func decibels(_ linear: Double, plus gain: Double = 0) -> String {
        let decibels = linear > 0 ? 20 * log10(linear) + gain : -96
        return "\(decimal(max(-96, decibels)))dB"
    }
}

extension MediaMetadata {
    /// The picture's width over its height, or the frame's where the
    /// picture's size isn't known.
    func aspectRatio(or frame: CGSize) -> Double {
        let size = presentationSize.width > 0 && presentationSize.height > 0 ? presentationSize : frame
        return size.height > 0 ? size.width / size.height : 16 / 9
    }
}

extension MarkupElement {
    /// Puts connected clips in a clip's place for them, or after its
    /// settings in a gap.
    mutating func insertAnchored(_ child: MarkupElement) {
        if let index = children.firstIndex(where: { $0.name == FCPXMLExporter.anchorMarker }) {
            children.insert(child, at: index)
        } else {
            children.append(child)
        }
    }

    /// Sets where an element starts in the storyline it's in, first among
    /// its attributes.
    mutating func setOffset(_ offset: CMTime) {
        attributes.removeAll { $0.name == "offset" }
        attributes.insert(("offset", InterchangeTime.string(offset)), at: 0)
    }

    /// Takes out the place kept for connected clips, here and below.
    mutating func removeAnchorMarkers() {
        children.removeAll { $0.name == FCPXMLExporter.anchorMarker }
        for index in children.indices { children[index].removeAnchorMarkers() }
    }

    /// Points a filter, and any filters inside it, at an effect resource.
    mutating func rewriteReferences(to ref: String) {
        if let index = attributes.firstIndex(where: { $0.name == "ref" }) { attributes[index].value = ref }
        for index in children.indices where children[index].name.hasPrefix("filter-") {
            children[index].rewriteReferences(to: ref)
        }
    }
}
