import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
import UniformTypeIdentifiers

/// Reads a sequence from Final Cut Pro 7 XML (`xmeml`), the format Premiere
/// Pro exports with File > Export > Final Cut Pro XML.
///
/// It's track based, as Montage is, so the tracks come across as they are:
/// video tracks bottom first, then audio tracks. Times are counted in frames
/// at a rate given as a whole-number timebase, slowed by 1000/1001 for NTSC.
/// A clip's picture and its sound are separate clips on video and audio
/// tracks, linked; where the sound is in step with the picture they're made
/// one clip, which plays both, and otherwise the picture's clip has its
/// audio detached and the sound clips play it.
///
/// What Montage keeps as clip settings (motion, opacity, audio levels and
/// pan) Final Cut 7 writes as effects, so those are read as settings.
struct XMEMLImporter {
    private var files: [String: MarkupElement] = [:]
    private let baseURL: URL?
    private var media = ImportedMedia()
    private var assembler = TimelineAssembler()
    private var report = ImportReport(format: .xmeml)
    private var settings = ProjectSettings()
    /// The sequences written out in full, by ID.
    private var sequences: [String: MarkupElement] = [:]
    /// The IDs of the nested sequences being read, so one inside itself isn't
    /// followed around forever.
    private var nesting: Set<String> = []
    /// How many nested sequences have been read.
    private var expansions = 0
    /// The audio clip items made part of a picture's clip, by `Placement.key`.
    private var mergedAudio: Set<String> = []
    /// Whether the track being read, or one a nested sequence is on, is turned off.
    private var isOnDisabledTrack = false
    /// The sequences' and clips' markers, where they fall on the timeline.
    private var markers: [Marker] = []

    static func read(_ root: MarkupElement, baseURL: URL?) throws -> ImportedProject {
        var importer = XMEMLImporter(root: root, baseURL: baseURL)
        return try importer.run(root)
    }

    private init(root: MarkupElement, baseURL: URL?) {
        self.baseURL = baseURL
        // A file or sequence is written out in full the first time it's
        // used, and by its ID alone after that.
        for element in root.allDescendants where !element.children.isEmpty {
            guard let id = element["id"] else { continue }
            if element.name == "file", files[id] == nil { files[id] = element }
            if element.name == "sequence", sequences[id] == nil { sequences[id] = element }
        }
    }

    private mutating func run(_ root: MarkupElement) throws -> ImportedProject {
        // Sequences at the top, or in a project's bin; not those nested in clips.
        let sequences = root.children("sequence") + root.children("project").flatMap {
            ([$0] + $0.allDescendants).filter { $0.name == "children" }.flatMap { $0.children("sequence") }
        }
        guard let sequence = sequences.first else { throw InterchangeError.noTimeline }
        if sequences.count > 1 { report.add(.otherTimelines(count: sequences.count - 1)) }

        let rate = Self.frameDuration(of: sequence)
        settings.frameDuration = rate
        if let characteristics = sequence.descendant("media", "video", "format", "samplecharacteristics"),
           let width = Double(characteristics.child("width")?.text ?? ""),
           let height = Double(characteristics.child("height")?.text ?? ""), width > 0, height > 0 {
            settings.renderSize = CGSize(width: width, height: height)
        }

        if let id = sequence["id"] { nesting.insert(id) }
        importTracks(of: sequence, placement: Placement(base: .zero, origin: .zero, rate: rate), lane: 0)

        var project = Project(settings: settings, media: media.items)
        (project.tracks, project.transitions) = assembler.timeline(report: &report)
        for marker in markers.sorted(by: { $0.time < $1.time }) {
            project.addMarker(at: marker.time, name: marker.name)
        }
        return ImportedProject(
            project: project, report: report, name: sequence.child("name")?.text, mediaSources: media.sources,
            mediaSourcePaths: media.writtenPaths
        )
    }

    // MARK: - Tracks

    /// A sequence's tracks, placed so its time `origin` falls at `base` on
    /// the timeline: the top sequence's at zero, a nested one's where its
    /// clip is.
    private mutating func importTracks(of sequence: MarkupElement, placement: Placement, lane: Int) {
        let audioTracks = sequence.descendant("media", "audio")?.children("track") ?? []
        let audioItems = audioTracks.filter(Self.isEnabled).flatMap { $0.children("clipitem") }
        let mutedItems = audioTracks.filter { !Self.isEnabled($0) }.flatMap { $0.children("clipitem") }

        for marker in sequence.children("marker") {
            guard let time = frames(marker.child("in")?.text, placement.rate).map(placement.timeline) else { continue }
            addMarker(marker, at: time, within: placement.window)
        }
        let videoTracks = placement.kinds.contains(.video) ? sequence.descendant("media", "video")?.children("track") ?? [] : []
        for (index, track) in videoTracks.enumerated() {
            importTrack(track, kind: .video, lane: lane + index, placement: placement, audioItems: audioItems)
        }
        guard placement.kinds.contains(.audio) else { return }
        for (index, track) in audioTracks.enumerated() {
            importTrack(track, kind: .audio, lane: lane - index, placement: placement,
                        audioItems: Self.isEnabled(track) ? audioItems : mutedItems)
        }
    }

    private struct Placement {
        /// The timeline time of `origin`, a time in the sequence.
        var base: CMTime
        var origin: CMTime
        /// The sequence's frame length, which its times are counted in.
        var rate: CMTime
        var window: CMTimeRange?
        /// The tracks brought in: a nested sequence's pictures and its sound
        /// are clip items of their own, each bringing in its own kind.
        var kinds: Set<Track.Kind> = [.video, .audio]
        /// Whether pictures play the sound in step with them.
        var playsLinkedSound = true

        func timeline(_ time: CMTime) -> CMTime { base + (time - origin) }

        /// A clip item as placed here: a nested sequence used twice has the
        /// same items at two places.
        func key(_ id: String) -> String {
            "\(id)@\(base.value)/\(base.timescale)@\(origin.value)/\(origin.timescale)"
        }
    }

    private mutating func importTrack(
        _ track: MarkupElement, kind: Track.Kind, lane: Int, placement: Placement, audioItems: [MarkupElement]
    ) {
        let wasOnDisabledTrack = isOnDisabledTrack
        isOnDisabledTrack = wasOnDisabledTrack || !Self.isEnabled(track)
        defer { isOnDisabledTrack = wasOnDisabledTrack }
        // The last transition, for a clip that starts inside it.
        var transitionStart: CMTime?
        // Where the last transition put its cut, for a clip that starts inside it.
        var transitionCut: CMTime?
        for (index, item) in track.children.enumerated() {
            switch item.name {
            case "transitionitem":
                let start = frames(item.child("start")?.text, placement.rate) ?? .zero
                let end = frames(item.child("end")?.text, placement.rate) ?? start
                let range = CMTimeRange(start: placement.timeline(start), end: placement.timeline(end))
                let name = item.descendant("effect", "name")?.text ?? "Transition"
                let cut = Self.cut(of: item, start: start, end: end)
                if let style = kind == .video ? Self.transitionStyle(item) : Self.crossfadeStyle(name) {
                    assembler.addTransition(range, lane: lane, as: style, name: name, trackKind: kind,
                                            cut: placement.timeline(cut))
                } else {
                    assembler.addTransition(range, lane: lane, trackKind: kind, cut: placement.timeline(cut))
                    report.add(.transition(name: name), time: range.start)
                }
                transitionStart = start
                transitionCut = cut
            case "clipitem":
                // The transition the clip ends inside, if it does.
                let next = track.children[(index + 1)...].prefix { $0.name != "clipitem" }.first { $0.name == "transitionitem" }
                let nextCut = next.flatMap { transition in
                    frames(transition.child("start")?.text, placement.rate).map { start in
                        Self.cut(of: transition, start: start, end: frames(transition.child("end")?.text, placement.rate) ?? start)
                    }
                }
                let cuts = transitionCut.flatMap { previous in nextCut.map { (previous, $0) } }
                importClipItem(item, kind: kind, lane: lane, placement: placement, transitionStart: transitionStart, cuts: cuts,
                               audioItems: audioItems)
            case "generatoritem":
                report.add(.generator(name: item.descendant("effect", "name")?.text ?? item.child("name")?.text ?? ""),
                           clipName: item.child("name")?.text,
                           time: frames(item.child("start")?.text, placement.rate).map(placement.timeline))
            default:
                break
            }
        }
    }

    /// What a transition becomes in Montage, by its wipe code or its name;
    /// fades to and from black aren't between two clips.
    private static func transitionStyle(_ transition: MarkupElement) -> TransitionStyle? {
        guard !(transition.child("alignment")?.text.lowercased().hasSuffix("black") ?? false), let effect = transition.child("effect") else {
            return nil
        }
        let isReversed = effect.child("reverse")?.text.uppercased() == "TRUE"
        let code = effect.child("wipecode").flatMap { Int($0.text) } ?? 0
        if code != 0 { return TransitionStyle(wipeCode: code, isReversed: isReversed) }
        guard var style = [effect.child("name")?.text, effect.child("effectid")?.text].lazy.compactMap({ TransitionStyle(named: $0) }).first else {
            return nil
        }
        if style.kind == .fadeThroughBlack, let isWhite = dipsToWhite(effect) {
            style.kind = isWhite ? .fadeThroughWhite : .fadeThroughBlack
        }
        return style
    }

    /// An audio transition, if it's a crossfade: Final Cut 7's Cross Fade,
    /// Premiere's Constant Power and Constant Gain.
    private static func crossfadeStyle(_ name: String) -> TransitionStyle? {
        let name = name.lowercased()
        return ["cross fade", "crossfade", "constant power", "constant gain"].contains(where: name.contains) ? .crossDissolve : nil
    }

    /// Whether the colour a dip goes through is nearer white than black, if
    /// it has one.
    private static func dipsToWhite(_ effect: MarkupElement) -> Bool? {
        for parameter in effect.children("parameter") {
            guard let value = parameter.child("value"), let red = value.child("red").flatMap({ Double($0.text) }),
                  let green = value.child("green").flatMap({ Double($0.text) }),
                  let blue = value.child("blue").flatMap({ Double($0.text) }) else { continue }
            return (red + green + blue) / 3 > 127.5
        }
        return nil
    }

    private static func isEnabled(_ track: MarkupElement) -> Bool {
        track.child("enabled")?.text.uppercased() != "FALSE"
    }

    // MARK: - Clips

    private mutating func importClipItem(
        _ item: MarkupElement, kind: Track.Kind, lane: Int, placement: Placement, transitionStart: CMTime?,
        cuts: (CMTime, CMTime)? = nil,
        audioItems: [MarkupElement]
    ) {
        if let id = item["id"], mergedAudio.contains(placement.key(id)) { return }
        let name = item.child("name")?.text
        let clipRate = item.child("rate").map(Self.frameDuration(of:)) ?? placement.rate
        let writtenIn = frames(item.child("in")?.text, clipRate) ?? .zero
        let sourceOut = frames(item.child("out")?.text, clipRate) ?? writtenIn
        let duration = sourceOut - writtenIn
        // Inside a transition, the start or end is written as -1.
        let start = frames(item.child("start")?.text, placement.rate)
        let end = frames(item.child("end")?.text, placement.rate)
        // Between two transitions, Final Cut 7 and Premiere count a clip
        // from where the first starts, its overlap included. Resolve gives
        // it only the length it plays from cut to cut, but still counts its
        // in point from where the first transition starts; its sound,
        // written without the transition, shows it. Such a clip starts at
        // the first cut, that far into its media.
        var inside = transitionStart
        var sourceIn = writtenIn
        if let (previous, next) = cuts, let transitionStart, start == nil, end == nil, next - previous == duration {
            inside = previous
            sourceIn = writtenIn + (previous - transitionStart)
        }
        guard let sequenceStart = start ?? end.map({ $0 - duration }) ?? inside, duration > .zero else { return }
        let timelineStart = placement.timeline(sequenceStart)

        let clipRange = CMTimeRange(start: timelineStart, duration: duration)
        let window = placement.window.map { $0.intersection(clipRange) } ?? clipRange
        // A clip's markers are timed in its media; those on the part used
        // are on the timeline.
        for marker in item.children("marker") {
            guard let time = frames(marker.child("in")?.text, clipRate).map({ timelineStart + ($0 - sourceIn) }) else { continue }
            addMarker(marker, at: time, within: window)
        }
        if item.child("enabled")?.text.uppercased() == "FALSE" {
            report.add(.disabledClip, clipName: name, time: timelineStart)
            return
        }

        // A nested sequence: its clips, played from the clip's in point.
        if let nested = item.child("sequence") {
            if !item.children("filter").isEmpty { report.add(.nestedSettings, clipName: name, time: timelineStart) }
            importNested(nested, in: item, kind: kind, lane: lane, audioItems: audioItems, placement: Placement(
                base: timelineStart, origin: sourceIn, rate: placement.rate, window: window,
                kinds: placement.kinds, playsLinkedSound: placement.playsLinkedSound
            ), clipName: name)
            return
        }
        if item.child("multiclip") != nil {
            report.add(.setting(name: "Multiclip"), clipName: name, time: timelineStart)
            return
        }
        guard let file = item.child("file").flatMap({ $0["id"].flatMap { files[$0] } ?? $0 }) else { return }
        // Resolve writes a compound clip as a file with an empty path and no
        // type, and leaves out what's inside it. Premiere leaves the path out
        // of its own synthetic media, such as Black Video, which it names
        // a source of instead, and those come in as missing media.
        if let path = file.child("pathurl"), path.text.isEmpty, file.child("mediaSource") == nil,
           ((file.child("name")?.text ?? name ?? "") as NSString).pathExtension.isEmpty {
            report.add(.setting(name: "Compound clip"), clipName: name, time: timelineStart)
            return
        }

        let mediaItem = mediaItem(for: file)
        var clip = Clip(
            content: mediaItem.content,
            sourceRange: CMTimeRange(start: mediaItem.kind == .image ? .zero : sourceIn, duration: duration),
            timelineStart: timelineStart
        )
        let toClip: (CMTime) -> CMTime = { $0 - sourceIn }
        var settingsFrom = [item]

        if kind == .video, let mode = item.child("compositemode")?.text, !mode.isEmpty {
            if let blendMode = XMEMLExporter.blendMode(for: mode) {
                clip.blendMode = blendMode
            } else {
                report.add(.setting(name: "Blend mode"), clipName: name, time: timelineStart)
            }
        }

        if kind == .video, mediaItem.kind != .audio {
            // The sound in step with this picture, if it's on the timeline.
            let inStep = audioItems.filter { audio in
                audio.child("file")?["id"] == file["id"]
                    && audio.child("start")?.text == item.child("start")?.text && audio.child("end")?.text == item.child("end")?.text
                    && audio.child("in")?.text == item.child("in")?.text && audio.child("out")?.text == item.child("out")?.text
                    && audio.child("enabled")?.text.uppercased() != "FALSE"
            }
            if let first = inStep.first, placement.playsLinkedSound {
                mergedAudio.formUnion(inStep.compactMap { $0["id"].map(placement.key) })
                settingsFrom.append(first)
            } else if mediaItem.metadata.hasAudio {
                clip.isAudioDetached = true
            }
        } else if kind == .audio {
            // A stereo pair is two clip items of one file, a channel each;
            // Montage plays the file's sound whole, so one clip is enough.
            if let id = item["id"] { mergedAudio.insert(placement.key(id)) }
            mergedAudio.formUnion(audioItems.filter {
                $0.child("file")?["id"] == file["id"] && $0.child("start")?.text == item.child("start")?.text
                    && $0.child("in")?.text == item.child("in")?.text
            }.compactMap { $0["id"].map(placement.key) })
        }

        for source in settingsFrom {
            applyFilters(of: source, to: &clip, item: mediaItem, isVideo: kind == .video, clipRate: clipRate,
                         toClip: toClip, clipName: name ?? mediaItem.name)
        }
        if let trimmed = clip.trimmed(to: window) {
            assembler.add(trimmed, kind: mediaItem.kind == .audio ? .audio : kind, lane: lane, name: name ?? mediaItem.name,
                          isOnDisabledTrack: isOnDisabledTrack)
        }
    }

    /// The clips of the sequence in a clip item, which may name one written
    /// out elsewhere.
    private mutating func importNested(
        _ reference: MarkupElement, in item: MarkupElement, kind: Track.Kind, lane: Int, audioItems: [MarkupElement],
        placement: Placement, clipName: String?
    ) {
        let id = reference["id"]
        guard let sequence = reference.children.isEmpty ? id.flatMap({ sequences[$0] }) : reference else {
            report.add(.setting(name: "Nested sequence"), clipName: clipName, time: placement.base)
            return
        }
        if let id, nesting.contains(id) { return }
        guard expansions < ProjectInterchange.maximumNestedExpansions else { return }
        expansions += 1
        if let id { nesting.insert(id) }
        defer { if let id { nesting.remove(id) } }

        var placement = placement
        placement.rate = Self.frameDuration(of: sequence)
        if kind == .audio {
            placement.kinds = [.audio]
        } else if let id {
            // Its sound, if the timeline has it as clip items of its own.
            let sounds = audioItems.filter { $0.child("sequence")?["id"] == id }
            if !sounds.isEmpty {
                placement.kinds = [.video]
                placement.playsLinkedSound = sounds.contains { sound in
                    ["start", "end", "in", "out"].allSatisfy { sound.child($0)?.text == item.child($0)?.text }
                }
            }
        }
        importTracks(of: sequence, placement: placement, lane: lane)
    }

    /// A time remap's graph, of the media's frame at each frame of the clip.
    private static func speedGraph(in effect: MarkupElement, rate: CMTime) -> TimeMap? {
        let graph = effect.children("parameter").first { $0.child("parameterid")?.text.lowercased() == "graphdict" }
        return TimeMap((graph?.children("keyframe") ?? []).compactMap { keyframe in
            guard let when = keyframe.child("when").flatMap({ Double($0.text) }),
                  let value = keyframe.child("value").flatMap({ Double($0.text) }) else { return nil }
            return .init(time: when * rate.seconds, media: value * rate.seconds)
        })
    }

    /// Final Cut 7 writes clip settings as effects: those Montage keeps as
    /// settings are read into them, effects that map onto Montage's become
    /// those, and anything else is kept turned off.
    private mutating func applyFilters(
        of item: MarkupElement, to clip: inout Clip, item mediaItem: MediaItem, isVideo: Bool, clipRate: CMTime,
        toClip: @escaping (CMTime) -> CMTime, clipName: String
    ) {
        // Read parameters through a copy: the lookups outlive this change.
        let reader = self
        for filter in item.children("filter") {
            guard let effect = filter.child("effect") else { continue }
            let id = effect.child("effectid")?.text ?? ""
            let name = effect.child("name")?.text ?? id
            let isEnabled = filter.child("enabled")?.text.uppercased() != "FALSE"
            let parameters = effect.children("parameter")
            func number(_ wanted: String) -> Animatable<Double>? {
                guard let parameter = parameters.first(where: {
                    ($0.child("parameterid")?.text ?? $0.child("name")?.text ?? "").lowercased() == wanted.lowercased()
                        || $0.child("name")?.text.lowercased() == wanted.lowercased()
                }) else { return nil }
                return reader.animatable(parameter, clipRate: clipRate, toClip: toClip) { Double($0.text) }
            }
            let effectIsVideo = effect.child("mediatype")?.text != "audio"

            switch id.lowercased() {
            case "basic":
                guard isEnabled else { continue }
                applyMotion(effect, to: &clip, item: mediaItem, clipRate: clipRate, toClip: toClip)
            case "opacity":
                if isEnabled, let opacity = number("opacity") { clip.opacity = opacity.mapped { max(0, min(1, $0 / 100)) } }
            case "audiolevels":
                if isEnabled, let level = number("level") { clip.volume = level.mapped { max(0, $0) } }
            case "audiopan":
                if isEnabled, let pan = number("pan"), pan.isAnimated || pan.value != 0 {
                    var parameters = Pan()
                    parameters.position = pan.mapped { max(-1, min(1, $0)) }
                    clip.effects.append(Effect(.pan(parameters)))
                }
            case "timeremap":
                // A constant speed, in percent. The clip's in and out are in
                // its frames at that speed: its media's, scaled by it.
                // Backwards, they're counted from the media's end; along a
                // speed graph, they're where to read it.
                guard clip.speed.isNormal, !clip.needsTimeMap, mediaItem.kind != .image else { continue }
                let isReversed = parameters.contains {
                    $0.child("parameterid")?.text.lowercased() == "reverse" && $0.child("value")?.text.uppercased() == "TRUE"
                }
                let isVariable = number("variablespeed").map { $0.value != 0 } ?? false
                let speed = number("speed")
                guard isReversed || isVariable || speed.map({ $0.isAnimated || abs($0.value - 100) > 0.001 }) == true else { continue }
                if !isReversed, !isVariable, let speed, !speed.isAnimated, let constant = ClipSpeed.imported(rate: speed.value / 100) {
                    clip.sourceRange.start = constant.mediaDuration(ofTimeline: clip.sourceRange.start)
                    clip.play(at: constant)
                } else if let map = Self.speedGraph(in: effect, rate: clipRate),
                          map.apply(to: &clip, from: clip.sourceRange.start.seconds, lasting: clip.duration.seconds,
                                    hasPicture: isVideo && mediaItem.kind == .video) {
                    break
                } else if isReversed, !isVariable, mediaItem.metadata.duration > .zero,
                          let constant = ClipSpeed.imported(rate: abs(speed?.value ?? 100) / 100, allowsNormal: true) {
                    let into = constant.mediaDuration(ofTimeline: clip.sourceRange.start)
                    clip.play(at: constant)
                    clip.isReversed = true
                    clip.sourceRange.start = max(.zero, mediaItem.metadata.duration - into - clip.sourceRange.duration)
                } else {
                    report.add(.speedChange, clipName: clipName, time: clip.timelineStart)
                }
            case "crop":
                guard isEnabled else { continue }
                // Each edge in percent of the picture.
                let edges: [(String, WritableKeyPath<ClipCrop, Animatable<Double>>)] = [
                    ("left", \.left), ("right", \.right), ("top", \.top), ("bottom", \.bottom),
                ]
                for (id, edge) in edges {
                    if let value = number(id), value.isAnimated || value.value != 0 {
                        clip.crop[keyPath: edge] = value.mapped { min(max($0 / 100, 0), 1) }
                    }
                }
                if let feather = number("edgefeather"), feather.isAnimated || feather.value != 0 {
                    report.add(.setting(name: "Crop softness"), clipName: clipName, time: clip.timelineStart)
                }
            default:
                let lookup = ImportedParameters { number($0) }
                if let kind = EffectMapping.xmeml(id: id, name: name, parameters: lookup, frameWidth: settings.renderSize.width) {
                    for setting in EffectMapping.settingsLeftOut(ofEffectNamed: name, id: id, parameters: lookup) {
                        report.add(.setting(name: setting), clipName: clipName, time: clip.timelineStart)
                    }
                    clip.effects.append(Effect(isEnabled: isEnabled, kind))
                    continue
                }
                report.add(.unsupportedEffect(name: name), clipName: clipName, time: clip.timelineStart)
                clip.effects.append(Effect(isEnabled: false, .unsupported(UnsupportedEffect(
                    format: InterchangeFormat.xmeml.rawValue, identifier: id, name: name, isVideo: effectIsVideo,
                    parameters: parameters.map { parameter in
                        .init(name: parameter.child("name")?.text ?? parameter.child("parameterid")?.text ?? "",
                              key: parameter.child("parameterid")?.text,
                              value: parameter.child("value").map { $0.children.isEmpty ? $0.text : $0.children.map(\.text).joined(separator: " ") },
                              isAnimated: parameter.child("keyframe") != nil)
                    },
                    original: filter.xmlString()
                ))))
            }
        }
    }

    /// Basic Motion: scale in percent of the media's own size, rotation
    /// clockwise in degrees, and the centre's offset from the frame's middle
    /// as a fraction of the media's own size, unscaled. Premiere writes
    /// a 3840 by 1080 picture moved 960 pixels right in an HD frame as 0.25
    /// across, and a 4096 by 2048 one at 140.7% moved 1440 pixels down as
    /// 0.703125 down.
    private mutating func applyMotion(
        _ effect: MarkupElement, to clip: inout Clip, item: MediaItem, clipRate: CMTime, toClip: @escaping (CMTime) -> CMTime
    ) {
        let parameters = effect.children("parameter")
        func parameter(_ id: String) -> MarkupElement? {
            parameters.first { $0.child("parameterid")?.text.lowercased() == id }
        }
        // Montage's pictures start fitted to the frame.
        let media = item.metadata.presentationSize
        let frame = settings.renderSize
        let fit = media.width > 0 && media.height > 0 ? min(frame.width / media.width, frame.height / media.height) : 1
        if let scale = parameter("scale").flatMap({ animatable($0, clipRate: clipRate, toClip: toClip) { Double($0.text) } }) {
            clip.transform.scale = scale.mapped { $0 / 100 / fit }
        }
        if let rotation = parameter("rotation").flatMap({ animatable($0, clipRate: clipRate, toClip: toClip) { Double($0.text) } }) {
            clip.transform.rotation = rotation
        }
        if let center = parameter("center").flatMap({ animatable($0, clipRate: clipRate, toClip: toClip, Self.point) }) {
            let size = media.width > 0 && media.height > 0 ? media : frame
            let across = frame.width > 0 ? size.width / frame.width : 1
            let down = frame.height > 0 ? size.height / frame.height : 1
            clip.transform.position = center.mapped { CGPoint(x: 0.5 + ($0.x - 0.5) * across, y: 0.5 + ($0.y - 0.5) * down) }
        }
        if let offset = parameter("centeroffset").flatMap({ animatable($0, clipRate: clipRate, toClip: toClip, Self.point) }),
           offset.isAnimated || offset.value != CGPoint(x: 0.5, y: 0.5) {
            report.add(.setting(name: "Anchor point"), clipName: item.name, time: clip.timelineStart)
        }
    }

    /// A centre as a Montage position: across and down from the top left.
    private static func point(_ value: MarkupElement) -> CGPoint? {
        guard let horizontal = Double(value.child("horiz")?.text ?? ""), let vertical = Double(value.child("vert")?.text ?? "") else {
            return nil
        }
        return CGPoint(x: 0.5 + horizontal, y: 0.5 + vertical)
    }

    /// A parameter's value, and its keyframes, timed from the clip's start.
    private func animatable<Value>(
        _ parameter: MarkupElement, clipRate: CMTime, toClip: (CMTime) -> CMTime, _ parse: (MarkupElement) -> Value?
    ) -> Animatable<Value>? {
        let keyframes = parameter.children("keyframe").compactMap { keyframe -> Keyframe<Value>? in
            guard let when = frames(keyframe.child("when")?.text, clipRate),
                  let value = keyframe.child("value").flatMap(parse) else { return nil }
            return Keyframe(time: toClip(when), value: value)
        }
        guard let value = parameter.child("value").flatMap(parse) ?? keyframes.first?.value else { return nil }
        return Animatable(value, keyframes: keyframes)
    }

    // MARK: - Media

    private mutating func mediaItem(for file: MarkupElement) -> MediaItem {
        let reference = ImportedMedia.reference(from: file.child("pathurl")?.text, relativeTo: baseURL)
        let url = reference?.url
        let name = file.child("name")?.text ?? url?.lastPathComponent ?? "Media"
        let rate = file.child("rate").map(Self.frameDuration(of:)) ?? settings.frameDuration
        let video = file.descendant("media", "video")
        let audio = file.descendant("media", "audio")
        let fileType = url.flatMap { UTType(filenameExtension: $0.pathExtension) }
            ?? UTType(filenameExtension: (name as NSString).pathExtension)
        let isImage = fileType?.conforms(to: .image) ?? false
        let kind: MediaItem.Kind = isImage ? .image : video != nil ? .video : .audio

        var metadata = MediaMetadata(duration: isImage ? .zero : frames(file.child("duration")?.text, rate) ?? .zero)
        if let characteristics = video?.child("samplecharacteristics") {
            metadata.naturalSize = CGSize(width: Double(characteristics.child("width")?.text ?? "") ?? 0,
                                          height: Double(characteristics.child("height")?.text ?? "") ?? 0)
            if !isImage { metadata.nominalFrameRate = 1 / rate.seconds }
        }
        if let audio, !isImage {
            metadata.audioChannelCount = Int(audio.child("channelcount")?.text ?? "") ?? 2
            metadata.audioSampleRate = Double(audio.descendant("samplecharacteristics", "samplerate")?.text ?? "") ?? 48000
        }
        return media.item(key: file["id"] ?? name, reference: reference, name: name, kind: kind, metadata: metadata)
    }

    // MARK: - Times

    /// Where a transition puts the cut between its clips: where Premiere
    /// says it is, in its ticks from the start, or its middle, unless it's
    /// aligned to start or end there.
    private static func cut(of transition: MarkupElement, start: CMTime, end: CMTime) -> CMTime {
        let ticks = transition.child("cutPointTicks").flatMap { Double($0.text) }.map { $0 / Double(PremiereProject.ticksPerSecond) }
        let rate = frameDuration(of: transition)
        if let ticks, ticks >= 0, transition.child("rate") != nil {
            let cut = start + InterchangeTime.conformed(CMTime(seconds: ticks, preferredTimescale: 254_016_000), to: rate)
            if cut <= end { return cut }
        }
        return switch transition.child("alignment")?.text.lowercased() {
        case "start", "start-black": start
        case "end", "end-black": end
        default: start + CMTimeMultiplyByRatio(end - start, multiplier: 1, divisor: 2)
        }
    }

    private static func frameDuration(of element: MarkupElement) -> CMTime {
        let rate = element.name == "rate" ? element : element.child("rate")
        let timebase = Int64(rate?.child("timebase")?.text ?? "") ?? 30
        return InterchangeTime.frameDuration(timebase: timebase, ntsc: rate?.child("ntsc")?.text.uppercased() == "TRUE")
    }

    /// A marker at `time` on the timeline, named by its comment if it has
    /// no name. A range marker is marked where it starts. Those outside
    /// `window`, on media trimmed off, aren't seen in the other app either.
    private mutating func addMarker(_ marker: MarkupElement, at time: CMTime, within window: CMTimeRange?) {
        if let window, time < window.start || time >= window.end { return }
        let name = marker.child("name")?.text ?? ""
        markers.append(Marker(time: time, name: name.isEmpty ? marker.child("comment")?.text ?? "" : name))
    }

    /// A count of frames as a time; nil for none, or for -1, which stands
    /// for a time inside a transition. Hiero writes whole frames as decimals.
    private func frames(_ text: String?, _ frameDuration: CMTime) -> CMTime? {
        guard let text = text?.trimmingCharacters(in: .whitespaces) else { return nil }
        guard let count = Int64(text) ?? Double(text).flatMap({ $0.isFinite ? Int64(exactly: $0.rounded()) : nil }),
              count >= 0 else { return nil }
        return InterchangeTime.frames(count, frameDuration: frameDuration)
    }
}
