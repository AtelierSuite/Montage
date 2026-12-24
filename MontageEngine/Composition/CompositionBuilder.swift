import AVFoundation
import CoreGraphics
import CoreMedia
import Synchronization

/// Turns a project into the AVFoundation objects that play and export it:
///
/// ```
/// Project ─► CompositionBuilder ─► AVComposition       (what plays when)
///                                  AVVideoComposition  (where each picture goes)
///                                  AVAudioMix          (how each clip sounds)
/// ```
///
/// Each video track of the timeline that isn't hidden becomes a composition
/// video track, a layer, and every track that isn't muted an audio track: a
/// video clip's own sound goes on its track's audio track unless it has been
/// detached, and an audio track's clips go on its own. Clips are cut out of
/// their media with `insertTimeRange`, and gaps between them are empty time,
/// which draws black and plays silence. Stills, text and shapes are placed
/// with filler that the compositor draws them over (see `StillFiller`), and
/// have no sound. Each audio track of the composition
/// has a tap that runs its clips' audio effects (see `audioTail(for:)` for
/// the room left for them to ring out).
///
/// The video composition draws with `VideoCompositor`, which stacks the
/// layers bottom to top and evaluates each clip's transform, opacity, blend
/// mode and effects every frame. It reads them from `snapshot`, so edits to
/// them show without a rebuild; only what's placed where is fixed here.
/// The taps apply each clip's volume too, read from `snapshot` the same way.
public struct CompositionBuilder: Sendable {
    public var project: Project
    public var mediaResolver: MediaResolver
    /// Where the compositor reads clip parameters and the audio taps read
    /// the clips' effects as they're edited, such as the playback
    /// controller's, so changes show and are heard without a rebuild. Nil
    /// reads them from `project` as it is, for a composition that shouldn't
    /// follow edits, such as an export's.
    public var snapshot: ProjectSnapshot?
    /// Whether frames may be rendered with the GPU.
    public var usesGPU = true
    /// The most video layers that show at once; clips past it are left out
    /// as `.tooManyLayers`, top layers first.
    public var maximumVideoLayers = VideoLayerLimit.standard
    /// Whether large video plays from its proxy, where one has been made, as
    /// preview may choose to. Export always uses the originals.
    public var usesProxies = false
    /// Media opened by earlier builds, to use again rather than open it
    /// afresh, such as the playback controller's. Nil opens everything.
    public var mediaCache: MediaCache?

    public init(project: Project, mediaResolver: MediaResolver, snapshot: ProjectSnapshot? = nil) {
        self.project = project
        self.mediaResolver = mediaResolver
        self.snapshot = snapshot
    }

    /// A builder for exporting: the originals, and as many layers as an
    /// export can show.
    public static func forExport(project: Project, mediaResolver: MediaResolver) -> CompositionBuilder {
        var builder = CompositionBuilder(project: project, mediaResolver: mediaResolver)
        builder.maximumVideoLayers = VideoLayerLimit.export
        return builder
    }

    /// The clips an export of the project would leave out, and why, found
    /// before it starts.
    public static func clipsLeftOutOfExport(of project: Project, mediaResolver: MediaResolver) async throws -> [SkippedClip] {
        var builder = forExport(project: project, mediaResolver: mediaResolver)
        builder.usesGPU = false
        return try await builder.build().skippedClips
    }

    /// How long a clip's sound keeps going after the clip ends, such as a
    /// reverb or delay ringing out, so the composition can leave room for it.
    ///
    /// The room is kept on the clip's composition track: the next clip on the
    /// same timeline track that starts before the tail is over goes on a
    /// composition track of its own, so nothing on the timeline moves. A tail
    /// runs on into empty time, or, after a track's last clip, into filler
    /// that the clip's tap silences, since a composition track can't end in
    /// empty time. A tail still ringing after the last clip of the timeline
    /// makes the composition longer than the project, so it isn't cut off.
    public static func audioTail(for clip: Clip) -> CMTime {
        clip.audioTail
    }

    /// Builds the composition. Clips whose media can't be found or used are
    /// left out as empty time and listed in `skippedClips`; only cancelling
    /// the task throws. Runs off the caller's actor, so the main actor can
    /// call it without waiting on the media being opened.
    @concurrent
    public func build() async throws -> BuiltComposition {
        let composition = AVMutableComposition()
        var media = MediaLoader(resolver: mediaResolver, usesProxies: usesProxies, cache: mediaCache)
        var skipped: [SkippedClip] = []
        var pictures: [LayerWriter] = []
        var sounds: [LayerWriter] = []
        let overLimit = VideoLayerLimit.clipsOverLimit(in: project, limit: maximumVideoLayers)

        let reversedCopies = DerivedMedia.reversedCopies(neededIn: project)
        // Reversed clips as clips of their backwards copies, playing forwards.
        var played: [Clip.ID: Clip] = [:]

        let solo = project.soloState
        for track in project.tracks {
            let wantsPicture = track.isSeen(videoSoloed: solo.video)
            let wantsSound = track.isHeard(anySoloed: solo.any)
            guard wantsPicture || wantsSound else { continue }
            var picture = wantsPicture ? LayerWriter(kind: .video, trackID: track.id) : nil
            // Where each clip placed on the picture's frames come from, for
            // the handles its transitions show.
            var pictureSources: [Clip.ID: PictureSource] = [:]
            // The track's sound, on as many composition tracks as it takes
            // to keep clips out of the tails of the ones before them.
            var sound: [LayerWriter] = []
            // Dissolves crossfade the sound of the clips they join, where
            // both have sound on this track.
            let crossfades = wantsSound ? project.placedTransitions(on: track).filter {
                track.kind == .audio || (!$0.outgoing.isAudioDetached && !$0.incoming.isAudioDetached)
            } : []
            var crossfadeFades: [Clip.ID: [AudioFade]] = [:]
            for placed in crossfades {
                let range = CMTimeRange(start: placed.cut - placed.beforeCut, end: placed.cut + placed.afterCut)
                crossfadeFades[placed.outgoing.id, default: []].append(AudioFade(timelineRange: range, from: 1, to: 0))
                crossfadeFades[placed.incoming.id, default: []].append(AudioFade(timelineRange: range, from: 0, to: 1))
            }
            var soundSources: [Clip.ID: SourceTrack] = [:]
            func placeSound(_ clip: Clip, from audio: SourceTrack) throws -> Bool {
                guard wantsSound else { return true }
                soundSources[clip.id] = audio
                // Clips that change pitch with their speed go on lanes of
                // their own, since the pitch is kept or not for a whole lane.
                let preservesPitch = clip.preservesPitch || clip.speed.isNormal
                let lane = sound.firstIndex { $0.ringsUntil <= clip.timelineStart && $0.preservesPitch == preservesPitch } ?? {
                    sound.append(LayerWriter(kind: .audio, trackID: track.id, preservesPitch: preservesPitch))
                    return sound.count - 1
                }()
                return try sound[lane].place(
                    clip, from: audio, in: composition, settings: project.settings,
                    fades: clip.ownAudioFades + (crossfadeFades[clip.id] ?? [])
                )
            }

            for clip in track.clips {
                try Task.checkCancellation()
                func skip(_ reason: SkippedClip.Reason) {
                    skipped.append(SkippedClip(clipID: clip.id, mediaID: clip.mediaID, reason: reason))
                }

                // Text and shapes have no media: like stills, they're placed
                // with filler, and the compositor draws them over it.
                if clip.content.isGenerated {
                    if track.kind != .video {
                        skip(.noUsableTrack)
                    } else if picture != nil {
                        switch await media.loadFiller() {
                        case .success(let filler):
                            do {
                                if try !picture!.place(clip, drawing: .drawn, naturalSize: .zero, filler: filler, in: composition) {
                                    skip(.outsideMedia)
                                } else {
                                    pictureSources[clip.id] = .drawn(.drawn, naturalSize: .zero, filler: filler)
                                }
                            } catch {
                                skip(.unreadable)
                            }
                        case .failure(let failure):
                            skip(failure.reason)
                        }
                    }
                    continue
                }
                guard let item = project.mediaItem(id: clip.mediaID) else {
                    skip(.mediaNotInProject)
                    continue
                }
                if item.kind == .image {
                    // A still has no sound, and only shows on a video track.
                    guard track.kind == .video else {
                        skip(.noUsableTrack)
                        continue
                    }
                    guard picture != nil else { continue }
                    let still: (image: StillImage, filler: SourceTrack)
                    switch await media.loadStill(item) {
                    case .success(let loaded): still = loaded
                    case .failure(let failure):
                        skip(failure.reason)
                        continue
                    }
                    do {
                        if try !picture!.place(clip, drawing: .still(still.image), naturalSize: still.image.size,
                                               filler: still.filler, in: composition) {
                            skip(.outsideMedia)
                        } else {
                            pictureSources[clip.id] = .drawn(.still(still.image), naturalSize: still.image.size, filler: still.filler)
                        }
                    } catch {
                        skip(.unreadable)
                    }
                    continue
                }
                var source: LoadedMedia
                switch await media.load(item) {
                case .success(let loaded): source = loaded
                case .failure(let failure):
                    skip(failure.reason)
                    continue
                }
                var clip = clip
                if clip.isReversed, clip.freezeTime == nil {
                    if let copy = reversedCopies[item.id], case .reversed(let range) = copy,
                       let backwards = await media.loadReversed(copy, of: item) {
                        clip = clip.playingForwards(inCopyOf: range)
                        source = backwards
                    } else {
                        // Until its copy is made, the frame it starts on.
                        clip.freezeTime = clip.sourceRange.end - project.settings.frameDuration
                    }
                    played[clip.id] = clip
                }

                do {
                    switch track.kind {
                    case .video:
                        guard let video = source.video else {
                            skip(.noUsableTrack)
                            continue
                        }
                        if picture != nil {
                            if overLimit.contains(clip.id) {
                                // Its sound still plays.
                                skip(.tooManyLayers)
                            } else if try !picture!.place(clip, from: video, in: composition, settings: project.settings) {
                                skip(.outsideMedia)
                                continue
                            } else {
                                pictureSources[clip.id] = .video(video)
                            }
                        }
                        if !clip.isAudioDetached, clip.freezeTime == nil, let audio = source.audio {
                            _ = try placeSound(clip, from: audio)
                        }
                    case .audio:
                        guard clip.freezeTime == nil else { continue }
                        guard let audio = source.audio else {
                            skip(.noUsableTrack)
                            continue
                        }
                        if try placeSound(clip, from: audio) == false {
                            skip(.outsideMedia)
                        }
                    }
                } catch {
                    skip(.unreadable)
                }
            }
            if let picture, picture.compositionTrack != nil {
                pictures.append(picture)
                // The track's transitions, on a layer of their own just over it.
                if let handles = try placeHandles(of: track, sources: pictureSources, played: played, in: composition) {
                    pictures.append(handles)
                }
            }
            sounds += sound.filter { $0.compositionTrack != nil }
            sounds += try placeAudioHandles(of: crossfades, sources: soundSources, played: played, track: track, in: composition)
        }

        media.trimCache()
        let writers = pictures + sounds
        guard !writers.isEmpty else {
            return BuiltComposition(
                project: project, composition: AVComposition(), videoComposition: nil, audioMix: nil,
                duration: .zero, videoLayers: [], audioLayers: [], skippedClips: skipped
            )
        }
        // A composition can't end in empty time, so it runs to the end of
        // the last clip placed: clips left out at the end shorten it. A tail
        // still ringing there runs on past it, over a black picture, so a
        // reverb or delay on the last clip isn't cut off.
        let lastClipEnd = writers.map(\.cursor).max() ?? .zero
        let end = max(lastClipEnd, sounds.map(\.ringsUntil).max() ?? .zero)
        for index in sounds.indices {
            try sounds[index].fillTail(before: end)
        }

        var meters: [Clip.ID: AudioMeter] = [:]
        let audioMix = sounds.isEmpty ? nil : audioMix(for: sounds, duration: end, meters: &meters)
        return BuiltComposition(
            project: project,
            composition: composition.copy() as! AVComposition,
            videoComposition: pictures.isEmpty ? nil : videoComposition(for: pictures, duration: end),
            audioMix: audioMix,
            duration: end,
            videoLayers: pictures.map(\.layer),
            audioLayers: sounds.map(\.layer),
            skippedClips: skipped,
            audioLevels: AudioLevels(meters)
        )
    }

    /// One instruction for each stretch of the timeline between the points
    /// where a clip starts or ends, holding the layers showing through it,
    /// bottom layer first, drawn over black by the custom compositor.
    private func videoComposition(for layers: [LayerWriter], duration: CMTime) -> AVVideoComposition {
        var cuts = Set([CMTime.zero, duration])
        for layer in layers {
            for segment in layer.layer.segments {
                cuts.insert(segment.timelineRange.start)
                cuts.insert(segment.timelineRange.end)
            }
        }
        // On one timescale, or a range's end, kept as its start and a rounded
        // duration, can overlap the next and the whole composition is refused.
        let timescale = cuts.map(\.timescale).max() ?? project.settings.frameDuration.timescale
        let times = Set(cuts.filter { $0 <= duration }.map { $0.convertScale(timescale, method: .roundHalfAwayFromZero) }).sorted()
        let snapshot = self.snapshot ?? ProjectSnapshot(project)
        let colorSpace = project.settings.colorSpace
        let instructions = zip(times, times.dropFirst()).map { start, end in
            var showing = layers.compactMap { $0.placement(at: start) }
            // A transition's handle shows with the clip it meets, the layer
            // just under it, and the two are mixed.
            for index in showing.indices.dropFirst() {
                guard let transition = showing[index].transition, showing[index - 1].transition == nil,
                      showing[index - 1].clip.id != showing[index].clip.id else { continue }
                showing[index - 1].transition = transition
            }
            return CompositorInstruction(
                timeRange: CMTimeRange(start: start, end: end), layers: showing,
                snapshot: snapshot, renderSize: project.settings.renderSize, usesGPU: usesGPU, colorSpace: colorSpace
            )
        }
        return AVVideoComposition(configuration: AVVideoComposition.Configuration(
            colorPrimaries: colorSpace.primaries,
            colorTransferFunction: colorSpace.transferFunction,
            colorYCbCrMatrix: colorSpace.matrix,
            customVideoCompositorClass: VideoCompositor.type(for: colorSpace),
            frameDuration: project.settings.frameDuration,
            instructions: instructions,
            renderSize: project.settings.renderSize
        ))
    }

    /// Each layer's tap, which runs its clips' effects and volume and meters
    /// them, adding their meters to `meters`.
    private func audioMix(for layers: [LayerWriter], duration: CMTime, meters: inout [Clip.ID: AudioMeter]) -> AVAudioMix {
        let mix = AVMutableAudioMix()
        let snapshot = self.snapshot ?? ProjectSnapshot(project)
        mix.inputParameters = layers.compactMap { layer in
            guard let parameters = layer.audioParameters else { return nil }
            parameters.audioTimePitchAlgorithm = layer.preservesPitch ? .spectral : .varispeed
            parameters.audioTapProcessor = AudioEffectsProcessor.tap(
                for: layer.layer, in: project, snapshot: snapshot, end: duration, meters: &meters
            )
            return parameters.copy() as? AVAudioMixInputParameters
        }
        return mix.copy() as! AVAudioMix
    }

    /// The frames a track's transitions show from beyond the ends of their
    /// clips, on a composition track of their own: over the stretch before
    /// each cut, the incoming clip's media from before its start, and after
    /// it, the outgoing clip's from after its end. Only transitions both of
    /// whose clips' pictures were placed play. Nil if none do.
    private func placeHandles(
        of track: Track, sources: [Clip.ID: PictureSource], played: [Clip.ID: Clip], in composition: AVMutableComposition
    ) throws -> LayerWriter? {
        var handles = LayerWriter(kind: .video, trackID: track.id)
        for placed in project.placedTransitions(on: track) {
            guard let from = sources[placed.outgoing.id], let to = sources[placed.incoming.id] else { continue }
            let transition = CompositorTransition(placed)
            let cut = placed.cut
            do {
                if placed.beforeCut > .zero {
                    try handles.placeHandle(
                        of: played[placed.incoming.id] ?? placed.incoming, over: CMTimeRange(start: cut - placed.beforeCut, end: cut), isIncoming: true,
                        from: to, frameDuration: project.settings.frameDuration, transition: transition, in: composition
                    )
                }
                if placed.afterCut > .zero {
                    try handles.placeHandle(
                        of: played[placed.outgoing.id] ?? placed.outgoing, over: CMTimeRange(start: cut, end: cut + placed.afterCut), isIncoming: false,
                        from: from, frameDuration: project.settings.frameDuration, transition: transition, in: composition
                    )
                }
            } catch {
                // The transition cuts instead; what's placed of it so far shows
                // as a dissolve with nothing.
                continue
            }
        }
        return handles.compositionTrack == nil ? nil : handles
    }

    /// The sound a track's dissolves play from beyond the ends of their
    /// clips, fading as the clips' own sound does, so the two crossfade:
    /// over the stretch before each cut, the incoming clip's media from
    /// before its start, and after it, the outgoing clip's from after its
    /// end. On lanes of their own, as many as overlapping handles need.
    private func placeAudioHandles(
        of crossfades: [PlacedTransition], sources: [Clip.ID: SourceTrack], played: [Clip.ID: Clip], track: Track,
        in composition: AVMutableComposition
    ) throws -> [LayerWriter] {
        var lanes: [LayerWriter] = []
        for placed in crossfades {
            guard let from = sources[placed.outgoing.id], let to = sources[placed.incoming.id] else { continue }
            let range = CMTimeRange(start: placed.cut - placed.beforeCut, end: placed.cut + placed.afterCut)
            let pieces: [(clip: Clip, source: SourceTrack, range: CMTimeRange, fade: AudioFade, isIncoming: Bool)] = [
                (played[placed.incoming.id] ?? placed.incoming, to, CMTimeRange(start: range.start, end: placed.cut), AudioFade(timelineRange: range, from: 0, to: 1), true),
                (played[placed.outgoing.id] ?? placed.outgoing, from, CMTimeRange(start: placed.cut, end: range.end), AudioFade(timelineRange: range, from: 1, to: 0), false),
            ]
            for piece in pieces where piece.range.duration > .zero {
                let preservesPitch = piece.clip.preservesPitch || piece.clip.speed.isNormal
                let lane = lanes.firstIndex { $0.cursor <= piece.range.start && $0.preservesPitch == preservesPitch } ?? {
                    lanes.append(LayerWriter(kind: .audio, trackID: track.id, preservesPitch: preservesPitch))
                    return lanes.count - 1
                }()
                try lanes[lane].placeAudioHandle(
                    of: piece.clip, over: piece.range, isIncoming: piece.isIncoming, from: piece.source,
                    fades: [piece.fade], in: composition
                )
            }
        }
        return lanes.filter { $0.compositionTrack != nil }
    }

    // MARK: - Fitting pictures

    /// Where a picture goes in the frame: turned upright by its track's
    /// preferred transform, fitted into the render size and centred, then
    /// scaled, turned clockwise and moved by the clip's transform at a time
    /// from the clip's start. In the video composition's coordinates, which
    /// start at the top left.
    static func layerTransform(
        naturalSize: CGSize, preferredTransform: CGAffineTransform, clipTransform: ClipTransform,
        renderSize: CGSize, at localTime: CMTime, fit: FrameFit = .fit
    ) -> CGAffineTransform {
        FrameComposer.fitTransform(
            naturalSize: naturalSize, preferredTransform: preferredTransform, renderSize: renderSize, fit: fit
        )
            .concatenating(FrameComposer.clipTransform(clipTransform, renderSize: renderSize, at: localTime))
    }
}

extension Clip {
    /// A reversed clip as one that plays forwards, showing the same, of a
    /// backwards copy of a stretch of its media.
    func playingForwards(inCopyOf range: CMTimeRange) -> Clip {
        var clip = self
        clip.isReversed = false
        clip.sourceRange = CMTimeRange(start: range.end - sourceRange.end, duration: sourceRange.duration)
        return clip
    }
}

// MARK: - Building a layer

/// One timeline track's picture or sound, as it's laid into a composition
/// track clip by clip.
private struct LayerWriter {
    let kind: CompositionLayer.Kind
    let trackID: Track.ID
    /// Whether the sound of clips at another speed keeps its pitch.
    var preservesPitch = true
    /// Made when the first clip is placed, so a track with nothing to play
    /// adds nothing to the composition.
    private(set) var compositionTrack: AVMutableCompositionTrack?
    /// Where the composition track ends so far.
    private(set) var cursor = CMTime.zero
    private(set) var segments: [CompositionLayer.Segment] = []
    /// For a video layer, what the compositor needs of each segment's clip.
    private(set) var placements: [CompositorLayer] = []
    private(set) var audioParameters: AVMutableAudioMixInputParameters?
    /// Where the last clip's sound stops ringing on, after its tail. Earlier
    /// than `cursor` when it has none, so only a tail keeps clips away.
    private(set) var ringsUntil = CMTime.negativeInfinity
    /// What the last clip played, for filler to keep the track going under
    /// its tail.
    private var lastPlaced: (source: SourceTrack, range: CMTimeRange)?

    init(kind: CompositionLayer.Kind, trackID: Track.ID, preservesPitch: Bool = true) {
        self.kind = kind
        self.trackID = trackID
        self.preservesPitch = preservesPitch
    }

    var layer: CompositionLayer {
        CompositionLayer(kind: kind, trackID: trackID, compositionTrackID: compositionTrack?.trackID ?? kCMPersistentTrackID_Invalid, segments: segments)
    }

    /// The clip the compositor draws at a time, if one plays then.
    func placement(at time: CMTime) -> CompositorLayer? {
        segments.firstIndex { $0.timelineRange.start <= time && time < $0.timelineRange.end }
            .flatMap { placements.indices.contains($0) ? placements[$0] : nil }
    }

    /// Puts as much of a clip as its media has at the clip's place on the
    /// timeline, after empty time from the clip before, played at the clip's
    /// speed. False when none of the clip's source range is in the media.
    mutating func place(
        _ clip: Clip, from source: SourceTrack, in composition: AVMutableComposition, settings: ProjectSettings,
        fades: [AudioFade] = []
    ) throws -> Bool {
        if let freezeTime = clip.freezeTime {
            return try placeFreeze(clip, showing: freezeTime, of: source, in: composition, frameDuration: settings.frameDuration)
        }
        let speed = clip.speed
        var sourceRange = clip.sourceRange.intersection(source.timeRange)
        guard sourceRange.duration > .zero else { return false }
        var start = clip.timelineStart + speed.timelineDuration(ofMedia: sourceRange.start - clip.sourceRange.start)
        var duration = speed.timelineDuration(ofMedia: sourceRange.duration)
        // Clips on a track shouldn't overlap; if one does, the earlier clip
        // wins and the later one loses its front.
        if start < cursor {
            let overlap = cursor - start
            guard overlap < duration else { return false }
            let skipped = speed.mediaDuration(ofTimeline: overlap)
            sourceRange = CMTimeRange(start: sourceRange.start + skipped, duration: sourceRange.duration - skipped)
            duration = duration - overlap
            start = cursor
        }

        guard let compositionTrack = makeCompositionTrack(in: composition) else { return false }
        if start > cursor {
            compositionTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, end: start))
        }
        let timelineRange = CMTimeRange(start: start, duration: duration)
        if let curve = clip.speedCurve {
            try insert(sourceRange, of: source.track, over: timelineRange, following: curve, in: compositionTrack)
        } else {
            try compositionTrack.insertTimeRange(sourceRange, of: source.track, at: start)
            if !speed.isNormal {
                compositionTrack.scaleTimeRange(CMTimeRange(start: start, duration: sourceRange.duration), toDuration: duration)
            }
        }
        cursor = timelineRange.end
        let tail = CompositionBuilder.audioTail(for: clip)
        ringsUntil = kind == .audio && tail > .zero ? cursor + tail : .negativeInfinity
        lastPlaced = (source, sourceRange)
        segments.append(CompositionLayer.Segment(clipID: clip.id, mediaID: clip.mediaID, timelineRange: timelineRange, sourceRange: sourceRange))

        if kind == .video {
            placements.append(CompositorLayer(
                source: .track(compositionTrack.trackID), clip: clip,
                naturalSize: source.naturalSize, preferredTransform: source.preferredTransform
            ))
        } else {
            setFades(over: timelineRange, fades: fades)
        }
        return true
    }

    /// Puts media over a stretch of the timeline at a speed that follows a
    /// curve, in steps too short to notice, each at a steady speed.
    private func insert(
        _ sourceRange: CMTimeRange, of track: AVAssetTrack, over timelineRange: CMTimeRange, following curve: SpeedCurve,
        in compositionTrack: AVMutableCompositionTrack
    ) throws {
        let steps = min(max(Int((timelineRange.duration.seconds / 0.1).rounded(.up)), 2), 400)
        var (start, sourceStart) = (timelineRange.start, sourceRange.start)
        for step in 1...steps {
            let position = Double(step) / Double(steps)
            let end = step == steps ? timelineRange.end : timelineRange.start
                + CMTime(seconds: timelineRange.duration.seconds * position, preferredTimescale: 90_000)
            let sourceEnd = step == steps ? sourceRange.end : sourceRange.start
                + CMTime(seconds: sourceRange.duration.seconds * curve.mediaFraction(at: position), preferredTimescale: 90_000)
            guard end > start, sourceEnd > sourceStart else { continue }
            let piece = CMTimeRange(start: sourceStart, end: sourceEnd)
            try compositionTrack.insertTimeRange(piece, of: track, at: start)
            compositionTrack.scaleTimeRange(CMTimeRange(start: start, duration: piece.duration), toDuration: end - start)
            (start, sourceStart) = (end, sourceEnd)
        }
    }

    /// Puts one frame of a clip's media over the whole of the clip. False
    /// when an earlier clip covers all of it.
    private mutating func placeFreeze(
        _ clip: Clip, showing time: CMTime, of source: SourceTrack, in composition: AVMutableComposition, frameDuration: CMTime
    ) throws -> Bool {
        let start = max(clip.timelineStart, cursor)
        let range = CMTimeRange(start: start, end: max(clip.timelineRange.end, start))
        guard range.duration > .zero, let compositionTrack = makeCompositionTrack(in: composition) else { return false }
        if start > cursor { compositionTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, end: start)) }
        guard let frame = try Self.hold(time, of: source, over: range, frameDuration: frameDuration, in: compositionTrack) else { return false }
        cursor = range.end
        ringsUntil = .negativeInfinity
        lastPlaced = nil
        segments.append(CompositionLayer.Segment(clipID: clip.id, mediaID: clip.mediaID, timelineRange: range, sourceRange: frame))
        placements.append(CompositorLayer(
            source: .track(compositionTrack.trackID), clip: clip, naturalSize: source.naturalSize, preferredTransform: source.preferredTransform
        ))
        return true
    }

    /// Puts the frame of a video at a time, or the nearest it has, over a
    /// stretch of a composition track. Returns the media used, or nil, with
    /// the stretch left empty, when there's none.
    @discardableResult
    private static func hold(
        _ time: CMTime, of video: SourceTrack, over range: CMTimeRange, frameDuration: CMTime, in compositionTrack: AVMutableCompositionTrack
    ) throws -> CMTimeRange? {
        let media = video.timeRange
        let frameStart = max(media.start, min(time, media.end - frameDuration))
        let frame = CMTimeRange(start: frameStart, duration: frameDuration).intersection(media)
        guard frame.isValid, frame.duration > .zero else {
            compositionTrack.insertEmptyTimeRange(range)
            return nil
        }
        try compositionTrack.insertTimeRange(frame, of: video.track, at: range.start)
        compositionTrack.scaleTimeRange(CMTimeRange(start: range.start, duration: frame.duration), toDuration: range.duration)
        return frame
    }

    /// The fades over a stretch of a lane, on the audio mix; the clip's own
    /// volume is the tap's.
    private func setFades(over timelineRange: CMTimeRange, fades: [AudioFade]) {
        let ramps = AudioFade.ramps(of: fades, over: timelineRange)
        if ramps.isEmpty {
            audioParameters?.setVolume(1, at: timelineRange.start)
        }
        for ramp in ramps {
            audioParameters?.setVolumeRamp(fromStartVolume: Float(ramp.start), toEndVolume: Float(ramp.end), timeRange: ramp.timeRange)
        }
    }

    /// Puts the sound from beyond one end of a clip over a stretch of the
    /// timeline, for a crossfade: from before its start for the clip the
    /// crossfade goes to, from after its end for the one it comes from.
    /// Where the media runs out, there's silence.
    mutating func placeAudioHandle(
        of clip: Clip, over range: CMTimeRange, isIncoming: Bool, from source: SourceTrack, fades: [AudioFade],
        in composition: AVMutableComposition
    ) throws {
        guard range.duration > .zero, range.start >= cursor, let compositionTrack = makeCompositionTrack(in: composition) else { return }
        if range.start > cursor {
            compositionTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, end: range.start))
        }
        let speed = clip.speed
        let length = speed.mediaDuration(ofTimeline: range.duration)
        let wanted = isIncoming
            ? CMTimeRange(start: clip.sourceRange.start - length, duration: length)
            : CMTimeRange(start: clip.sourceRange.end, duration: length)
        let available = wanted.intersection(source.timeRange)
        if available.isValid, !available.isEmpty, available.duration > .zero {
            let duration = speed.timelineDuration(ofMedia: available.duration)
            let start = isIncoming ? range.end - duration : range.start
            if start > range.start { compositionTrack.insertEmptyTimeRange(CMTimeRange(start: range.start, end: start)) }
            try compositionTrack.insertTimeRange(available, of: source.track, at: start)
            if !speed.isNormal {
                compositionTrack.scaleTimeRange(CMTimeRange(start: start, duration: available.duration), toDuration: duration)
            }
            let end = start + duration
            if end < range.end { compositionTrack.insertEmptyTimeRange(CMTimeRange(start: end, end: range.end)) }
            segments.append(CompositionLayer.Segment(
                clipID: clip.id, mediaID: clip.mediaID, timelineRange: CMTimeRange(start: start, duration: duration), sourceRange: available
            ))
            setFades(over: range, fades: fades)
        } else {
            compositionTrack.insertEmptyTimeRange(range)
        }
        cursor = range.end
        lastPlaced = nil
    }

    /// Puts a clip the compositor draws itself (a still, text or a shape) at
    /// its place on the timeline, after empty time from the clip before: the
    /// filler, stretched to the clip's length, holds its time, and the
    /// compositor draws the picture over it. False when an earlier clip
    /// covers all of it.
    mutating func place(
        _ clip: Clip, drawing source: CompositorLayer.Source, naturalSize: CGSize, filler: SourceTrack,
        in composition: AVMutableComposition
    ) throws -> Bool {
        var sourceRange = clip.sourceRange
        var start = clip.timelineStart
        if start < cursor {
            let overlap = cursor - start
            guard overlap < sourceRange.duration else { return false }
            sourceRange = CMTimeRange(start: sourceRange.start + overlap, duration: sourceRange.duration - overlap)
            start = cursor
        }
        guard sourceRange.duration > .zero, let compositionTrack = makeCompositionTrack(in: composition) else { return false }
        if start > cursor {
            compositionTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, end: start))
        }
        let piece = min(sourceRange.duration, filler.timeRange.duration)
        try compositionTrack.insertTimeRange(CMTimeRange(start: filler.timeRange.start, duration: piece), of: filler.track, at: start)
        if piece < sourceRange.duration {
            compositionTrack.scaleTimeRange(CMTimeRange(start: start, duration: piece), toDuration: sourceRange.duration)
        }
        let timelineRange = CMTimeRange(start: start, duration: sourceRange.duration)
        cursor = timelineRange.end
        ringsUntil = .negativeInfinity
        lastPlaced = nil
        segments.append(CompositionLayer.Segment(clipID: clip.id, mediaID: clip.mediaID, timelineRange: timelineRange, sourceRange: sourceRange))
        placements.append(CompositorLayer(source: source, clip: clip, naturalSize: naturalSize, preferredTransform: .identity))
        return true
    }

    /// Puts frames from beyond one end of a clip, its handle, over a
    /// stretch of the timeline, for a transition: from before its start for
    /// the clip the transition goes to, from after its end for the one it
    /// comes from. Where the media runs out, the nearest frame it has is
    /// held for the rest. A still, text or shape is drawn on.
    mutating func placeHandle(
        of clip: Clip, over range: CMTimeRange, isIncoming: Bool, from source: PictureSource, frameDuration: CMTime,
        transition: CompositorTransition, in composition: AVMutableComposition
    ) throws {
        guard range.duration > .zero, range.start >= cursor, let compositionTrack = makeCompositionTrack(in: composition) else { return }
        if range.start > cursor {
            compositionTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, end: range.start))
        }
        // The media under the stretch, at the clip's speed.
        let length = clip.speed.mediaDuration(ofTimeline: range.duration)
        let wanted = isIncoming
            ? CMTimeRange(start: clip.sourceRange.start - length, duration: length)
            : CMTimeRange(start: clip.sourceRange.end, duration: length)
        let placement: CompositorLayer
        switch source {
        case .video(let video) where clip.freezeTime != nil:
            try Self.hold(clip.freezeTime!, of: video, over: range, frameDuration: frameDuration, in: compositionTrack)
            placement = CompositorLayer(
                source: .track(compositionTrack.trackID), clip: clip, naturalSize: video.naturalSize,
                preferredTransform: video.preferredTransform, transition: transition
            )
        case .video(let video):
            let media = video.timeRange
            var available = wanted.intersection(media)
            if !available.isValid || available.duration < .zero { available = CMTimeRange(start: wanted.start, duration: .zero) }
            let held = length - available.duration
            /// A frame of the media, held for a while at a time on the timeline.
            func hold(_ time: CMTime, for duration: CMTime, at start: CMTime) throws {
                guard duration > .zero else { return }
                try Self.hold(
                    time, of: video, over: CMTimeRange(start: start, duration: duration), frameDuration: frameDuration, in: compositionTrack
                )
            }
            if isIncoming {
                let first = available.duration > .zero ? available.start : clip.sourceRange.start
                try hold(first, for: held, at: range.start)
                if available.duration > .zero {
                    try compositionTrack.insertTimeRange(available, of: video.track, at: range.start + held)
                }
            } else {
                if available.duration > .zero {
                    try compositionTrack.insertTimeRange(available, of: video.track, at: range.start)
                }
                let last = (available.duration > .zero ? available.end : clip.sourceRange.end) - frameDuration
                try hold(last, for: held, at: range.start + available.duration)
            }
            if length != range.duration {
                compositionTrack.scaleTimeRange(CMTimeRange(start: range.start, duration: length), toDuration: range.duration)
            }
            placement = CompositorLayer(
                source: .track(compositionTrack.trackID), clip: clip, naturalSize: video.naturalSize,
                preferredTransform: video.preferredTransform, transition: transition
            )
        case .drawn(let drawn, let naturalSize, let filler):
            let piece = min(range.duration, filler.timeRange.duration)
            try compositionTrack.insertTimeRange(CMTimeRange(start: filler.timeRange.start, duration: piece), of: filler.track, at: range.start)
            if piece < range.duration {
                compositionTrack.scaleTimeRange(CMTimeRange(start: range.start, duration: piece), toDuration: range.duration)
            }
            placement = CompositorLayer(
                source: drawn, clip: clip, naturalSize: naturalSize, preferredTransform: .identity, transition: transition
            )
        }
        cursor = range.end
        segments.append(CompositionLayer.Segment(clipID: clip.id, mediaID: clip.mediaID, timelineRange: range, sourceRange: wanted))
        placements.append(placement)
    }

    /// The composition track, made when the first clip is placed.
    private mutating func makeCompositionTrack(in composition: AVMutableComposition) -> AVMutableCompositionTrack? {
        if compositionTrack == nil {
            let mediaType: AVMediaType = kind == .video ? .video : .audio
            compositionTrack = composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
            if let compositionTrack, kind == .audio {
                audioParameters = AVMutableAudioMixInputParameters(track: compositionTrack)
            }
        }
        return compositionTrack
    }

    /// Keeps the track going under the last clip's tail, as far as `end`.
    /// Empty time can't end a track, so it's filled with the clip's own
    /// media, stretched if it's shorter, which the clip's tap silences.
    mutating func fillTail(before end: CMTime) throws {
        guard let compositionTrack, let lastPlaced, ringsUntil > cursor else { return }
        let fill = min(ringsUntil, end) - cursor
        guard fill > .zero else { return }
        let piece = min(fill, lastPlaced.range.duration)
        try compositionTrack.insertTimeRange(CMTimeRange(start: lastPlaced.range.start, duration: piece), of: lastPlaced.source.track, at: cursor)
        if piece < fill {
            compositionTrack.scaleTimeRange(CMTimeRange(start: cursor, duration: piece), toDuration: fill)
        }
        cursor = cursor + fill
    }
}

/// Where a clip placed on a picture layer gets its frames.
private enum PictureSource {
    /// A video track's.
    case video(SourceTrack)
    /// The compositor draws them, over filler that holds the time.
    case drawn(CompositorLayer.Source, naturalSize: CGSize, filler: SourceTrack)
}

// MARK: - Loading media

/// A track of a media file, with what placing it needs to know.
private struct SourceTrack: @unchecked Sendable {
    let track: AVAssetTrack
    let timeRange: CMTimeRange
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform
}

private struct LoadedMedia: @unchecked Sendable {
    /// Kept for as long as their tracks are used: a track only holds on to
    /// its asset weakly, and can't be inserted once the asset is gone. The
    /// media's own, and any copy made from it played in its place.
    let assets: [AVURLAsset]
    let video: SourceTrack?
    let audio: SourceTrack?
}

private struct LoadFailure: Error {
    let reason: SkippedClip.Reason
}

/// Media opened for compositions, kept from one build to the next so an
/// edit doesn't open every file again. Kept by media item, file and whether
/// proxies play; whatever the latest build didn't use is let go. Empty it
/// when the files behind the media may have changed, such as when media is
/// relinked or copies are made from it.
public final class MediaCache: Sendable {
    fileprivate struct Key: Hashable {
        let id: MediaItem.ID
        let url: URL
        let usesProxies: Bool
    }

    fileprivate enum Entry {
        case media(LoadedMedia)
        case still(StillImage)
    }

    private struct State {
        var entries: [Key: Entry] = [:]
        var filler: LoadedMedia?
    }

    private let state = Mutex(State())

    public init() {}

    /// Lets go of everything, so the next build opens the files afresh.
    public func removeAll() {
        state.withLock { $0 = State() }
    }

    /// How many media files are kept.
    public var count: Int {
        state.withLock { $0.entries.count }
    }

    fileprivate subscript(key: Key) -> Entry? {
        state.withLock { $0.entries[key] }
    }

    fileprivate func insert(_ entry: Entry, for key: Key) {
        state.withLock { $0.entries[key] = entry }
    }

    fileprivate func keep(only keys: Set<Key>) {
        state.withLock { $0.entries = $0.entries.filter { keys.contains($0.key) } }
    }

    fileprivate var filler: LoadedMedia? {
        get { state.withLock { $0.filler } }
        set { state.withLock { $0.filler = newValue } }
    }
}

/// Opens each media item's file once per build, however many clips use it,
/// or takes it from the cache where an earlier build opened it.
private struct MediaLoader {
    let resolver: MediaResolver
    let usesProxies: Bool
    let cache: MediaCache?
    private var loaded: [MediaItem.ID: Result<LoadedMedia, LoadFailure>] = [:]
    private var stills: [MediaItem.ID: Result<StillImage, LoadFailure>] = [:]
    private var reversed: [MediaItem.ID: LoadedMedia] = [:]
    /// What still images are placed with, opened once per build.
    private var filler: Result<LoadedMedia, LoadFailure>?
    /// What this build took from the cache or put in it.
    private var used: Set<MediaCache.Key> = []

    init(resolver: MediaResolver, usesProxies: Bool, cache: MediaCache?) {
        self.resolver = resolver
        self.usesProxies = usesProxies
        self.cache = cache
    }

    /// Nil for a file that isn't there, which can't be used from the cache.
    private func key(for item: MediaItem) -> MediaCache.Key? {
        guard let url = resolver.url(for: item), (try? url.checkResourceIsReachable()) == true else { return nil }
        return MediaCache.Key(id: item.id, url: url, usesProxies: usesProxies && item.kind != .image)
    }

    /// Lets the cache go of media this build didn't use.
    func trimCache() {
        cache?.keep(only: used)
    }

    mutating func load(_ item: MediaItem) async -> Result<LoadedMedia, LoadFailure> {
        if let result = loaded[item.id] { return result }
        let key = key(for: item)
        if let key, case .media(let cached) = cache?[key] {
            used.insert(key)
            loaded[item.id] = .success(cached)
            return .success(cached)
        }
        let result = await Self.open(item, resolver: resolver, usesProxies: usesProxies)
        loaded[item.id] = result
        if let cache, let key, case .success(let opened) = result {
            cache.insert(.media(opened), for: key)
            used.insert(key)
        }
        return result
    }

    /// The backwards copy of a media item, if it's been made.
    mutating func loadReversed(_ copy: DerivedMedia, of item: MediaItem) async -> LoadedMedia? {
        if let loaded = reversed[item.id] { return loaded }
        guard let url = resolver.url(for: item, copy), (try? url.checkResourceIsReachable()) == true else { return nil }
        let key = MediaCache.Key(id: item.id, url: url, usesProxies: false)
        if case .media(let cached) = cache?[key] {
            used.insert(key)
            reversed[item.id] = cached
            return cached
        }
        guard case .success(let opened) = await Self.open(url) else { return nil }
        reversed[item.id] = opened
        if let cache {
            cache.insert(.media(opened), for: key)
            used.insert(key)
        }
        return opened
    }

    /// A still image, and the filler to place its clip with.
    mutating func loadStill(_ item: MediaItem) async -> Result<(image: StillImage, filler: SourceTrack), LoadFailure> {
        let image: StillImage
        let key = key(for: item)
        var opened = stills[item.id]
        if opened == nil, let key, case .still(let cached) = cache?[key] {
            opened = .success(cached)
            used.insert(key)
        }
        switch opened ?? Self.openStill(item, resolver: resolver) {
        case .success(let still):
            if stills[item.id] == nil, let cache, let key, !used.contains(key) {
                cache.insert(.still(still), for: key)
                used.insert(key)
            }
            stills[item.id] = .success(still)
            image = still
        case .failure(let failure):
            stills[item.id] = .failure(failure)
            return .failure(failure)
        }
        return await loadFiller().map { (image, $0) }
    }

    /// The filler that stills, text and shapes are placed with, opened once
    /// per build, or once for the cache.
    mutating func loadFiller() async -> Result<SourceTrack, LoadFailure> {
        if filler == nil, let cached = cache?.filler {
            filler = .success(cached)
        }
        if filler == nil {
            do {
                filler = await Self.open(try await StillFiller.shared.url())
                if case .success(let opened) = filler { cache?.filler = opened }
            } catch {
                StillFiller.logger.error("Couldn't make the filler: \(error.localizedDescription, privacy: .public)")
                filler = .failure(LoadFailure(reason: .unreadable))
            }
        }
        switch filler! {
        case .success(let loaded):
            guard let video = loaded.video else { return .failure(LoadFailure(reason: .unreadable)) }
            return .success(video)
        case .failure(let failure): return .failure(failure)
        }
    }

    private static func openStill(_ item: MediaItem, resolver: MediaResolver) -> Result<StillImage, LoadFailure> {
        guard let url = resolver.url(for: item), (try? url.checkResourceIsReachable()) == true else {
            return .failure(LoadFailure(reason: .fileNotFound))
        }
        guard let image = StillImage(id: item.id, url: url) else { return .failure(LoadFailure(reason: .unreadable)) }
        return .success(image)
    }

    private static func open(_ item: MediaItem, resolver: MediaResolver, usesProxies: Bool) async -> Result<LoadedMedia, LoadFailure> {
        guard let url = resolver.url(for: item), (try? url.checkResourceIsReachable()) == true else {
            return .failure(LoadFailure(reason: .fileNotFound))
        }
        let opened = await open(url)
        guard case .success(let loaded) = opened else { return opened }
        var assets = loaded.assets, video = loaded.video, audio = loaded.audio
        do {
            // Mono sound plays from a stereo copy where there is one, so it
            // can be panned.
            if audio != nil, DerivedMedia.stereoAudio.applies(to: item),
               let stereo = await derivedTrack(.stereoAudio, of: item, mediaType: .audio, resolver: resolver) {
                assets.append(stereo.asset)
                audio = try await source(stereo.track)
            }
            // Large video's picture plays from its proxy, if asked to and
            // there is one; its sound is still the original's.
            if usesProxies, video != nil, DerivedMedia.proxy.applies(to: item),
               let proxy = await derivedTrack(.proxy, of: item, mediaType: .video, resolver: resolver) {
                assets.append(proxy.asset)
                video = try await source(proxy.track)
            }
        } catch {
            // A copy that can't be used leaves the original as it is.
            return .success(loaded)
        }
        return .success(LoadedMedia(assets: assets, video: video, audio: audio))
    }

    private static func open(_ url: URL) async -> Result<LoadedMedia, LoadFailure> {
        // Precise timing, so cuts land on the frames the timeline shows.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let video = try await asset.loadTracks(withMediaType: .video).first
            // Phones add extra audio tracks, such as spatial audio, that are
            // turned off; the main one is the first that's on.
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            var audio = audioTracks.first
            for track in audioTracks where try await track.load(.isEnabled) {
                audio = track
                break
            }
            guard video != nil || audio != nil else { return .failure(LoadFailure(reason: .unreadable)) }
            return .success(LoadedMedia(assets: [asset], video: try await source(video), audio: try await source(audio)))
        } catch {
            return .failure(LoadFailure(reason: .unreadable))
        }
    }

    /// The first track of a kind in a copy made from an item's media, if
    /// one's been made and can be read.
    private static func derivedTrack(
        _ kind: DerivedMedia, of item: MediaItem, mediaType: AVMediaType, resolver: MediaResolver
    ) async -> (asset: AVURLAsset, track: AVAssetTrack)? {
        guard let url = resolver.url(for: item, kind), (try? url.checkResourceIsReachable()) == true else { return nil }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: mediaType).first else { return nil }
        return (asset, track)
    }

    private static func source(_ track: AVAssetTrack?) async throws -> SourceTrack? {
        guard let track else { return nil }
        // Inserting a track needs its format descriptions loaded, or it fails.
        let (timeRange, naturalSize, preferredTransform, _) = try await track.load(
            .timeRange, .naturalSize, .preferredTransform, .formatDescriptions
        )
        return SourceTrack(track: track, timeRange: timeRange, naturalSize: naturalSize, preferredTransform: preferredTransform)
    }
}
