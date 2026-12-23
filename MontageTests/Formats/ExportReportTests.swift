import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// What each interchange export says it couldn't write.
struct ExportReportTests {
    private func seconds(_ value: Int64, _ timescale: Int32 = 1) -> CMTime { CMTime(value: value, timescale: timescale) }

    private let item = MediaItem(name: "A.mov", kind: .video, location: .package(path: "Media/A.mov"), metadata: MediaMetadata(
        duration: CMTime(value: 20, timescale: 1), naturalSize: CGSize(width: 1920, height: 1080), nominalFrameRate: 30,
        audioChannelCount: 2, audioSampleRate: 48000
    ))

    private func issues(of change: (inout Clip) -> Void, as format: InterchangeFormat, track: Track.Kind = .video) -> [ExportReport.Issue] {
        var clip = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(4)))
        change(&clip)
        return issues(in: Project(media: [item], tracks: [Track(kind: track, clips: [clip])]), as: format)
    }

    private func issues(in project: Project, as format: InterchangeFormat) -> [ExportReport.Issue] {
        ProjectInterchange.exportReport(for: project, as: format, mediaResolver: .none).items.map(\.issue)
            .filter { $0 != .missingMedia(file: "A.mov") }
    }

    private static let formats: [InterchangeFormat] = [.fcpxml, .xmeml, .edl, .otio]

    @Test(arguments: formats) func aPlainCutLosesNothing(_ format: InterchangeFormat) {
        #expect(issues(of: { _ in }, as: format).isEmpty)
    }

    @Test func eachFormatSaysWhatItDrops() {
        let change: (inout Clip) -> Void = {
            $0.crop = ClipCrop(left: 0.2, softness: 0.1)
            $0.blendMode = .hue
            $0.opacity = Animatable(0.5)
            $0.audioFadeIn = CMTime(value: 1, timescale: 1)
        }
        #expect(issues(of: change, as: .fcpxml) == [.leftOut(.cropSoftness)])
        #expect(issues(of: change, as: .xmeml) == [.leftOut(.cropSoftness), .leftOut(.blendMode), .fadesAsKeyframes])
        #expect(issues(of: change, as: .edl)
            == [.leftOut(.crop), .leftOut(.cropSoftness), .leftOut(.opacity), .leftOut(.blendMode), .leftOut(.audioFades)])
        #expect(issues(of: change, as: .otio)
            == [.montageOnly(.crop), .montageOnly(.cropSoftness), .montageOnly(.opacity), .montageOnly(.blendMode), .montageOnly(.audioFades)])
    }

    @Test func speedRamps() {
        let change: (inout Clip) -> Void = { $0.speedCurve = SpeedCurve.Preset.speedUp.curve }
        #expect(issues(of: change, as: .fcpxml).isEmpty)
        #expect(issues(of: change, as: .xmeml).isEmpty)
        #expect(issues(of: change, as: .edl) == [.steadySpeed])
        #expect(issues(of: change, as: .otio) == [.montageOnly(.speedRamp)])
        for format in Self.formats { #expect(issues(of: { $0.isReversed = true }, as: format).isEmpty) }
    }

    @Test func effectsAndMasks() {
        let mosaic = Effect(.mosaic(Mosaic())).kind.reportName, reverb = Effect(.reverb(Reverb())).kind.reportName
        var pixelate = Mosaic()
        pixelate.style = .pixelate
        let change: (inout Clip) -> Void = {
            $0.effects = [Effect(.mosaic(pixelate), mask: Mask(.ellipse)), Effect(.reverb(Reverb()))]
        }
        #expect(issues(of: change, as: .fcpxml) == [.montageOnly(.mask(effect: mosaic)), .montageOnly(.effect(name: reverb))])
        #expect(issues(of: change, as: .xmeml) == [.leftOut(.mask(effect: mosaic)), .leftOut(.effect(name: reverb))])
        #expect(issues(of: change, as: .edl) == [.leftOut(.effect(name: mosaic)), .leftOut(.effect(name: reverb))])
        #expect(issues(of: change, as: .otio) == [.montageOnly(.effect(name: mosaic)), .montageOnly(.effect(name: reverb))])
        // On an audio track, only the sound's effects matter.
        #expect(issues(of: change, as: .edl, track: .audio) == [.leftOut(.effect(name: reverb))])
    }

    @Test func effectsKeptFromOtherFormats() {
        let glow = UnsupportedEffect(format: "xmeml", identifier: "glow", name: "Glow", isVideo: true, original: "<filter/>")
        let change: (inout Clip) -> Void = { $0.effects = [Effect(isEnabled: false, .unsupported(glow))] }
        #expect(issues(of: change, as: .fcpxml) == [.leftOut(.effect(name: "Glow"))])
        #expect(issues(of: change, as: .xmeml).isEmpty)
    }

    @Test func easingAndChangingGain() {
        var gain = Gain()
        gain.decibels = Animatable(0, keyframes: [Keyframe(time: .zero, value: 0), Keyframe(time: seconds(1), value: 6)])
        #expect(issues(of: { $0.effects = [Effect(.gain(gain))] }, as: .fcpxml).isEmpty)
        #expect(issues(of: {
            $0.effects = [Effect(.gain(gain))]
            $0.volume = Animatable(1, keyframes: [Keyframe(time: .zero, value: 0, interpolation: .hold), Keyframe(time: seconds(1), value: 1)])
        }, as: .fcpxml) == [.easing, .flattened(.effect(name: Effect.Kind.gain(gain).reportName))])
    }

    @Test func trackStateTransitionsAndMissingMedia() {
        let a = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(4)))
        let b = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(4)), timelineStart: seconds(4))
        let shape = Clip(content: .shape(ShapeContent()), sourceRange: CMTimeRange(start: .zero, duration: seconds(4)), timelineStart: seconds(8))
        var track = Track(kind: .video, clips: [a, b, shape])
        track.isLocked = true
        track.isSolo = true
        var project = Project(media: [item], tracks: [track])
        project.transitions = [
            ClipTransition(kind: .push, from: a.id, to: b.id, duration: seconds(1)), ClipTransition(from: b.id, to: shape.id, duration: seconds(1)),
        ]
        #expect(issues(in: project, as: .edl) == [
            .leftOut(.trackLock(track: "V1")), .leftOut(.trackSolo(track: "V1")), .leftOut(.shape),
            .shownAsDissolve(name: "Push Left"), .leftOut(.transition(name: "Cross Dissolve")),
        ])
        let report = ProjectInterchange.exportReport(for: project, as: .otio, mediaResolver: .none)
        #expect(report.items(in: .missingMedia).map(\.issue) == [.missingMedia(file: "A.mov")])
        #expect(report.items(in: .montageOnly).map(\.issue) == [.montageOnly(.shape)])
    }

    @Test func everyIssueHasAMessage() {
        let issues: [ExportReport.Issue] = [
            .leftOut(.crop), .extraTrack, .disabledTrack, .montageOnly(.mask(effect: "Mosaic")), .flattened(.volume), .easing,
            .shownAsDissolve(name: "Push"), .fadesAsKeyframes, .stretchedToFit, .missingMedia(file: "A.mov"),
        ]
        for issue in issues { #expect(!issue.message.hasPrefix("Interchange.") && !issue.message.contains("Interchange.")) }
    }
}
