import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

struct TimelineAssemblerTests {
    private func time(_ seconds: Int64) -> CMTime { CMTime(value: seconds * 30, timescale: 30) }

    private func clip(at start: Int64, for duration: Int64, from source: Int64 = 0) -> Clip {
        Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: time(source), duration: time(duration)), timelineStart: time(start))
    }

    @Test func trimsTheStartAndEndOfAClip() throws {
        let trimmed = try #require(clip(at: 10, for: 6, from: 100).trimmed(to: CMTimeRange(start: time(12), end: time(15))))
        #expect(trimmed.timelineStart == time(12))
        #expect(trimmed.sourceRange == CMTimeRange(start: time(102), duration: time(3)))
    }

    @Test func trimsAtTheClipsSpeed() throws {
        var fast = clip(at: 0, for: 8)
        fast.speed = try #require(ClipSpeed(media: 2, timeline: 1))
        let trimmed = try #require(fast.trimmed(to: CMTimeRange(start: time(1), end: time(3))))
        #expect(trimmed.sourceRange == CMTimeRange(start: time(2), duration: time(4)))
    }

    @Test func leavesNothingOutsideTheRange() {
        #expect(clip(at: 0, for: 4).trimmed(to: CMTimeRange(start: time(4), end: time(8))) == nil)
    }

    @Test func keepsEveryKeyframeInItsPlaceOnTheTimeline() throws {
        var original = clip(at: 0, for: 10)
        original.opacity = Animatable(1, keyframes: [Keyframe(time: time(2), value: 0), Keyframe(time: time(6), value: 1)])
        original.crop.left = Animatable(0, keyframes: [Keyframe(time: time(4), value: 0.5)])
        var gain = Gain()
        gain.decibels = Animatable(0, keyframes: [Keyframe(time: time(5), value: -6)])
        original.effects = [Effect(.gain(gain))]

        let trimmed = try #require(original.trimmed(to: CMTimeRange(start: time(3), end: time(10))))
        #expect(trimmed.opacity.keyframes.map(\.time) == [time(-1), time(3)])
        #expect(trimmed.crop.left.keyframes.map(\.time) == [time(1)])
        guard case .gain(let shifted) = trimmed.effects.first?.kind else { Issue.record("Gain was lost"); return }
        #expect(shifted.decibels.keyframes.map(\.time) == [time(2)])
        #expect(abs(trimmed.opacity.value(at: time(1)) - original.opacity.value(at: time(4))) < 1e-9)
    }

    @Test func leavesKeyframesAloneWhenOnlyTheEndIsTrimmed() throws {
        var original = clip(at: 0, for: 10)
        original.opacity = Animatable(1, keyframes: [Keyframe(time: time(2), value: 0)])
        let trimmed = try #require(original.trimmed(to: CMTimeRange(start: time(0), end: time(5))))
        #expect(trimmed.opacity == original.opacity)
    }

    @Test func cutsOverlappingClipsHalfwayThroughTheirTransition() throws {
        var assembler = TimelineAssembler()
        var incoming = clip(at: 8, for: 10, from: 20)
        incoming.opacity = Animatable(1, keyframes: [Keyframe(time: time(4), value: 0)])
        assembler.add(clip(at: 0, for: 12), kind: .video, lane: 0, name: nil)
        assembler.add(incoming, kind: .video, lane: 0, name: nil)
        assembler.addTransition(CMTimeRange(start: time(8), end: time(12)), lane: 0, as: .crossDissolve, name: "Cross Dissolve")
        var report = ImportReport(format: .fcpxml)
        let (tracks, transitions) = assembler.timeline(report: &report)

        let clips = try #require(tracks.first?.clips)
        #expect(clips.map(\.timelineRange) == [
            CMTimeRange(start: time(0), end: time(10)), CMTimeRange(start: time(10), end: time(18)),
        ])
        #expect(clips[1].sourceRange.start == time(22))
        #expect(clips[1].opacity.keyframes.map(\.time) == [time(2)])
        let transition = try #require(transitions.first)
        #expect(transition.kind == .crossDissolve)
        #expect(transition.beforeCut == time(2) && transition.afterCut == time(2))
        #expect(report.items.isEmpty)
    }
}
