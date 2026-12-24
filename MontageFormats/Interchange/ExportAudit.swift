import CoreMedia
import Foundation
import MontageEngine

/// Goes over a project for what an export in one of the formats can't
/// write as it is. Kept in step with the exporters: what one learns to
/// write is taken out of its rules here.
struct ExportAudit {
    let project: Project
    let mediaResolver: MediaResolver
    private var report: ExportReport

    private var format: InterchangeFormat { report.format }

    static func report(for project: Project, as format: InterchangeFormat, mediaResolver: MediaResolver) -> ExportReport {
        var audit = ExportAudit(project: project, mediaResolver: mediaResolver, report: ExportReport(format: format))
        audit.run()
        return audit.report
    }

    private mutating func run() {
        let edl = format == .edl ? EDLExporter.placement(in: project) : nil
        var written: Set<Clip.ID> = []
        var usedMedia: Set<MediaItem.ID> = []
        for (index, track) in project.tracks.enumerated() {
            checkState(of: track, at: index)
            for clip in track.clips {
                if let edl, !edl.kept.contains(track.id) {
                    let isDisabled = track.kind == .video ? track.isHidden : track.isMuted
                    report.add(isDisabled ? .disabledTrack : .extraTrack, clipName: name(of: clip), time: clip.timelineStart)
                    continue
                }
                guard checkContent(of: clip) else { continue }
                written.insert(clip.id)
                if let id = clip.mediaID { usedMedia.insert(id) }
                checkSettings(of: clip, on: track)
                checkEffects(of: clip, on: track)
            }
        }
        checkTransitions(between: written)
        checkCaptions()
        for item in project.media where usedMedia.contains(item.id) && !isFound(item) {
            report.add(.missingMedia(file: item.name), clipName: nil)
        }
    }

    private mutating func checkCaptions() {
        let track = project.captions
        guard let first = track.captions.first else { return }
        switch format {
        case .otio:
            report.add(.montageOnly(.captions), time: first.timelineRange.start)
        case .fcpxml:
            let isPlain = track.style == CaptionTrack.defaultStyle && track.position == CaptionTrack.defaultPosition
            if !isPlain { report.add(.leftOut(.captionStyle), time: first.timelineRange.start) }
        default:
            report.add(.leftOut(.captions), time: first.timelineRange.start)
        }
    }

    private func isFound(_ item: MediaItem) -> Bool {
        guard let url = mediaResolver.url(for: item) else { return false }
        return !url.isFileURL || FileManager.default.fileExists(atPath: url.path)
    }

    private func name(of clip: Clip) -> String? {
        switch clip.content {
        case .media, .image: project.mediaItem(id: clip.mediaID)?.name
        case .text(let text): text.string.split(whereSeparator: \.isNewline).first.map(String.init)
        case .shape: nil
        }
    }

    private mutating func add(_ issue: ExportReport.Issue, on clip: Clip) {
        report.add(issue, clipName: name(of: clip), time: clip.timelineStart)
    }

    // MARK: - Tracks

    private mutating func checkState(of track: Track, at index: Int) {
        guard !track.clips.isEmpty else { return }
        let number = project.tracks[...index].count { $0.kind == track.kind }
        let name = track.name ?? (track.kind == .video ? "V\(number)" : "A\(number)")
        if track.isLocked, format != .xmeml { report.add(.leftOut(.trackLock(track: name))) }
        if track.isSolo { report.add(.leftOut(.trackSolo(track: name))) }
    }

    // MARK: - Clips

    /// Whether the clip goes out at all, reporting it if it doesn't.
    private mutating func checkContent(of clip: Clip) -> Bool {
        let element: ExportReport.Element
        switch clip.content {
        case .media, .image: return project.mediaItem(id: clip.mediaID) != nil
        case .shape: element = .shape
        case .text(let text): element = text.string.isEmpty ? .emptyText : .text
        }
        switch format {
        case .otio:
            add(.montageOnly(element), on: clip)
            return true
        case .fcpxml where element == .text:
            return true
        default:
            add(.leftOut(element), on: clip)
            return false
        }
    }

    private mutating func checkSettings(of clip: Clip, on track: Track) {
        let item = project.mediaItem(id: clip.mediaID)
        let isPicture = track.kind == .video && item?.kind != .audio
        let isMedia = item != nil
        var used: [ExportReport.Element] = []
        if isPicture {
            if clip.transform != ClipTransform() { used.append(.transform) }
            var edges = clip.crop
            edges.softness = ClipCrop().softness
            if !edges.isEmpty { used.append(.crop) }
            if clip.crop.softness != ClipCrop().softness { used.append(.cropSoftness) }
            if isMedia, clip.fit != .fit { used.append(.fit) }
            if clip.opacity != Animatable(1) { used.append(.opacity) }
            if clip.blendMode != .normal { used.append(.blendMode) }
        }
        if playsSound(clip, on: track) {
            if clip.volume != Animatable(1) { used.append(.volume) }
            if clip.audioFadeIn > .zero || clip.audioFadeOut > .zero { used.append(.audioFades) }
            if !clip.speed.isNormal || clip.speedCurve != nil, !clip.preservesPitch { used.append(.pitch) }
        }
        if clip.speedCurve != nil, clip.freezeTime == nil {
            switch format {
            case .otio: add(.montageOnly(.speedRamp), on: clip)
            case .edl: add(.steadySpeed, on: clip)
            default: break
            }
        }
        for element in used {
            switch format {
            case .otio:
                add(.montageOnly(element), on: clip)
            case .fcpxml:
                if element == .cropSoftness || (element == .crop && !isMedia) { add(.leftOut(element), on: clip) }
            case .xmeml:
                if element == .fit {
                    if clip.fit == .stretch { add(.stretchedToFit, on: clip) }
                } else if element == .audioFades {
                    add(.fadesAsKeyframes, on: clip)
                } else if element == .cropSoftness || element == .pitch
                    || (element == .blendMode && XMEMLExporter.compositeMode(for: clip.blendMode) == nil) {
                    add(.leftOut(element), on: clip)
                }
            default:
                add(.leftOut(element), on: clip)
            }
        }
        if format == .fcpxml || format == .xmeml, usesOtherEasing(clip, on: track) { add(.easing, on: clip) }
    }

    private func playsSound(_ clip: Clip, on track: Track) -> Bool {
        guard let item = project.mediaItem(id: clip.mediaID), item.kind != .image, item.metadata.hasAudio else { return false }
        return track.kind == .audio || !clip.isAudioDetached
    }

    /// Whether any of the settings written has keyframes eased in a way
    /// the format has no name for: all but straight lines in Final Cut 7's.
    private func usesOtherEasing(_ clip: Clip, on track: Track) -> Bool {
        var finder = EasingFinder(allowsEasing: format == .fcpxml)
        if track.kind == .video {
            finder.visit(clip.opacity)
            finder.visit(clip.transform.position)
            finder.visit(clip.transform.scale)
            finder.visit(clip.transform.rotation)
            finder.visit(clip.crop.left)
            finder.visit(clip.crop.right)
            finder.visit(clip.crop.top)
            finder.visit(clip.crop.bottom)
        }
        if playsSound(clip, on: track) { finder.visit(clip.volume) }
        return finder.isFound
    }

    private struct EasingFinder {
        let allowsEasing: Bool
        var isFound = false

        mutating func visit<Value>(_ animatable: Animatable<Value>) {
            // The last keyframe's easing leads nowhere.
            for keyframe in animatable.keyframes.dropLast() {
                switch keyframe.interpolation {
                case .linear: break
                case .easeIn, .easeOut, .easeInOut: if !allowsEasing { isFound = true }
                case .hold, .bezier: isFound = true
                }
            }
        }
    }

    // MARK: - Effects

    private mutating func checkEffects(of clip: Clip, on track: Track) {
        let isPicture = track.kind == .video && project.mediaItem(id: clip.mediaID)?.kind != .audio
        let sounds = playsSound(clip, on: track)
        var hasPan = false
        for effect in clip.effects where effect.kind.isVideo ? isPicture : sounds {
            let name = effect.kind.reportName
            switch effect.kind {
            case .gain(let gain) where format == .fcpxml || format == .xmeml:
                if effect.isEnabled, gain.decibels.isAnimated, clip.volume.isAnimated || gains(of: clip).count > 1 {
                    add(.flattened(.effect(name: name)), on: clip)
                }
                continue
            case .pan where format == .fcpxml || format == .xmeml:
                if effect.isEnabled {
                    if hasPan { add(.leftOut(.effect(name: name)), on: clip) }
                    hasPan = true
                }
                continue
            default:
                break
            }
            switch format {
            case .otio:
                add(.montageOnly(.effect(name: name)), on: clip)
            case .fcpxml:
                checkFinalCutEffect(effect, name: name, on: clip)
            case .xmeml:
                if !XMEMLExporter.writes(effect) {
                    add(.leftOut(.effect(name: name)), on: clip)
                } else if effect.mask != nil {
                    add(.leftOut(.mask(effect: name)), on: clip)
                }
            default:
                add(.leftOut(.effect(name: name)), on: clip)
            }
        }
    }

    private func gains(of clip: Clip) -> [Gain] {
        clip.effects.filter(\.isEnabled).compactMap { if case .gain(let gain) = $0.kind { gain } else { nil } }
            .filter(\.decibels.isAnimated)
    }

    private mutating func checkFinalCutEffect(_ effect: Effect, name: String, on clip: Clip) {
        switch effect.kind {
        case .unsupported(let unsupported):
            if unsupported.format != InterchangeFormat.fcpxml.rawValue || unsupported.original == nil {
                add(.leftOut(.effect(name: name)), on: clip)
            }
            return
        case .mosaic(let mosaic) where mosaic.style != .checkerboard:
            break
        case .colorCorrection(let correction):
            // Final Cut's sliders hold these three; the rest is Montage's own.
            var shared = ColorCorrection()
            shared.exposure = correction.exposure
            shared.contrast = correction.contrast
            shared.saturation = correction.saturation
            if shared != correction { add(.montageOnly(.effect(name: name)), on: clip) }
        default:
            add(.montageOnly(.effect(name: name)), on: clip)
            return
        }
        if effect.mask != nil { add(.montageOnly(.mask(effect: name)), on: clip) }
    }

    // MARK: - Transitions

    private mutating func checkTransitions(between written: Set<Clip.ID>) {
        for placed in project.placedTransitions() {
            let track = project.tracks[placed.trackIndex]
            // On a track that isn't in the file, its clips are reported.
            guard format != .edl || EDLExporter.placement(in: project).kept.contains(track.id) else { continue }
            let style = TransitionStyle(placed.transition.transition)
            if !written.contains(placed.transition.outgoing.id) || !written.contains(placed.transition.incoming.id) {
                report.add(.leftOut(.transition(name: style.name)), time: placed.transition.cut)
            } else if format == .xmeml, XMEMLExporter.span(of: placed.transition, in: project) == nil {
                report.add(.leftOut(.transition(name: style.name)), time: placed.transition.cut)
            } else if format == .edl, style.kind != .crossDissolve, style.wipeCode == nil {
                report.add(.shownAsDissolve(name: style.name), time: placed.transition.cut)
            }
        }
    }
}
