import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// Reversed, frozen and ramped clips, out to each format and back.
struct RetimingInterchangeTests {
    private static func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }

    private static let item = MediaItem(name: "A.mov", kind: .video, location: .package(path: "Media/A.mov"), metadata: MediaMetadata(
        duration: seconds(20), naturalSize: CGSize(width: 1920, height: 1080), nominalFrameRate: 30,
        audioChannelCount: 2, audioSampleRate: 48000
    ))

    enum Retiming: CaseIterable {
        case reversed, fastReversed, frozen, ramp, reversedRamp

        func apply(to clip: inout Clip) {
            switch self {
            case .reversed: clip.isReversed = true
            case .fastReversed:
                clip.isReversed = true
                clip.speed = ClipSpeed(media: 2, timeline: 1)!
            case .frozen: clip.freeze(at: seconds(7))
            case .ramp: clip.speedCurve = SpeedCurve.Preset.speedUp.curve
            case .reversedRamp:
                clip.speedCurve = SpeedCurve.Preset.slowMiddle.curve
                clip.isReversed = true
            }
        }
    }

    private static let resolver = MediaResolver { URL(filePath: "/tmp/\($0.name)") }

    private func project(_ retiming: Retiming) -> Project {
        var clip = Clip(mediaID: Self.item.id, sourceRange: CMTimeRange(start: Self.seconds(3), duration: Self.seconds(4)),
                        timelineStart: Self.seconds(2))
        retiming.apply(to: &clip)
        let before = Clip(mediaID: Self.item.id, sourceRange: CMTimeRange(start: .zero, duration: Self.seconds(2)))
        return Project(media: [Self.item], tracks: [Track(kind: .video, clips: [before, clip])])
    }

    private func data(_ project: Project, as format: InterchangeFormat) -> Data {
        switch format {
        case .fcpxml: ProjectInterchange.fcpxml(for: project, named: "P", mediaResolver: Self.resolver)
        case .xmeml: ProjectInterchange.xmeml(for: project, named: "P", mediaResolver: Self.resolver)
        case .edl: ProjectInterchange.edl(for: project, named: "P", mediaResolver: Self.resolver)
        default: ProjectInterchange.otio(for: project, named: "P", mediaResolver: Self.resolver)
        }
    }

    @Test(arguments: [InterchangeFormat.fcpxml, .xmeml, .edl, .otio], Retiming.allCases)
    func comesBackShowingTheSameFrames(_ format: InterchangeFormat, _ retiming: Retiming) throws {
        let original = project(retiming)
        let imported = try ProjectInterchange.read(data(original, as: format))
        let clip = try #require(original.tracks[0].clips.last)
        let back = try #require(imported.project.tracks.first { $0.kind == .video }?.clips.last)
        #expect(!imported.report.items.contains { $0.issue == .speedChange })
        #expect(back.timelineRange == clip.timelineRange)
        #expect(back.isReversed == clip.isReversed)
        #expect((back.freezeTime != nil) == (clip.freezeTime != nil))
        // An edit decision list has only one speed for a clip.
        let steps = format == .edl && clip.speedCurve != nil ? [0.0, 1] : [0, 0.2, 0.5, 0.8, 1]
        for step in steps {
            let time = clip.timelineStart + CMTimeMultiplyByFloat64(clip.duration, multiplier: step)
            #expect(abs(back.sourceTime(time).seconds - clip.sourceTime(time).seconds) < 0.07, "at \(step)")
        }
    }

    @Test func otherAppsOTIOPlaysBackwardsAndFreezes() throws {
        for (retiming, name) in [(Retiming.fastReversed, "LinearTimeWarp"), (.frozen, "FreezeFrame")] {
            let written = String(decoding: data(project(retiming), as: .otio), as: UTF8.self)
            #expect(written.contains("\(name).1"))
            let foreign = written.replacingOccurrences(of: "\"Montage\"", with: "\"Other\"")
            let clip = try #require(try ProjectInterchange.read(Data(foreign.utf8)).project.tracks.first { $0.kind == .video }?.clips.last)
            #expect(clip.isReversed == (retiming == .fastReversed))
            #expect(clip.freezeTime == (retiming == .frozen ? Self.seconds(7) : nil))
        }
    }

    @Test func aMapThatGoesBothWaysIsLeftOut() throws {
        var clip = Clip(mediaID: Self.item.id, sourceRange: CMTimeRange(start: .zero, duration: Self.seconds(4)))
        let map = try #require(TimeMap([.init(time: 0, media: 0), .init(time: 2, media: 3), .init(time: 4, media: 1)]))
        let whole = map.apply(to: &clip, from: 0, lasting: 4, hasPicture: true)
        #expect(!whole && !clip.needsTimeMap && clip.speed.isNormal)
        let part = map.apply(to: &clip, from: 2, lasting: 2, hasPicture: true)
        #expect(part && clip.isReversed)
    }

    @Test func trimmingARetimedClipKeepsItsFrames() throws {
        for retiming in Retiming.allCases {
            let clip = try #require(project(retiming).tracks[0].clips.last)
            let trimmed = try #require(clip.trimmed(to: CMTimeRange(start: Self.seconds(2.5), end: Self.seconds(3.5))))
            for time in [2.5, 3, 3.5].map(Self.seconds) {
                #expect(abs(trimmed.sourceTime(time).seconds - clip.sourceTime(time).seconds) < 0.02)
            }
        }
    }
}
