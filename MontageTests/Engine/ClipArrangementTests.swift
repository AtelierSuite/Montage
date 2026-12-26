import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

/// Seconds, as the times the tests build their timelines from.
private func s(_ seconds: Int64) -> CMTime {
    CMTime(value: seconds, timescale: 1)
}

private func range(_ start: Int64, _ duration: Int64) -> CMTimeRange {
    CMTimeRange(start: s(start), duration: s(duration))
}

struct DeleteTests {
    @Test func deletingLeavesAGap() {
        var fixture = TimelineFixture([(0, 0, 2), (2, 0, 2), (4, 0, 2)])
        fixture.project.removeClips([fixture.id(1)])
        #expect(fixture.clips.map(\.timelineStart) == [s(0), s(4)])
    }

    @Test func rippleDeletingClosesTheGapsOnTheirTracks() {
        var fixture = TimelineFixture([(0, 0, 2), (2, 0, 2), (5, 0, 2), (7, 0, 2)])
        let other = Clip(mediaID: fixture.video.id, sourceRange: range(0, 2), timelineStart: s(6))
        fixture.project.tracks.append(Track(kind: .audio, clips: [other]))
        fixture.project.rippleDeleteClips([fixture.id(0), fixture.id(2)])
        // The gap between the second and third clips stays.
        #expect(fixture.clips.map(\.timelineStart) == [s(0), s(3)])
        #expect(fixture.project.tracks[1].clips[0].timelineStart == s(6))
    }
}

struct MoveTests {
    @Test func movesAlongATrack() {
        var fixture = TimelineFixture([(0, 0, 2), (4, 0, 2)])
        fixture.project.moveClips([fixture.id(0)], by: s(7))
        #expect(fixture.clips.map(\.timelineStart) == [s(4), s(7)])
    }

    @Test func neverMovesBeforeTheStart() {
        var fixture = TimelineFixture([(2, 0, 2), (6, 0, 2)])
        fixture.project.moveClips([fixture.id(0), fixture.id(1)], by: s(-5))
        // Held back so the first starts at the start, the second as far behind.
        #expect(fixture.clips.map(\.timelineStart) == [s(0), s(4)])
    }

    @Test func coversWhatItLandsOn() {
        var fixture = TimelineFixture([(0, 0, 2), (4, 0, 6)])
        let moved = fixture.id(0)
        fixture.project.moveClips([moved], by: s(6))
        // Lands in the middle of the second clip, cutting it in two around it.
        #expect(fixture.clips.map(\.timelineRange) == [range(4, 2), range(6, 2), range(8, 2)])
        #expect(fixture.clips[1].id == moved)
        #expect(fixture.clips[2].sourceRange == range(4, 2))
    }

    @Test func movesOntoAnotherTrackOfTheSameKind() {
        var fixture = TimelineFixture([(0, 0, 2)])
        fixture.project.tracks.append(Track(kind: .video))
        fixture.project.tracks.append(Track(kind: .audio))
        let id = fixture.id(0)
        fixture.project.moveClips([id], by: .zero, trackOffsets: [.video: 1])
        #expect(fixture.project.tracks[0].clips.isEmpty)
        #expect(fixture.project.tracks[1].clips.map(\.id) == [id])
        // Audio tracks are no place for it.
        fixture.project.moveClips([id], by: .zero, trackOffsets: [.audio: 1])
        #expect(fixture.project.tracks[1].clips.map(\.id) == [id])
    }

    @Test func makesOneTrackForClipsMovedPastTheLast() {
        var fixture = TimelineFixture([(0, 0, 2), (3, 0, 2)])
        fixture.project.tracks.append(Track(kind: .audio))
        fixture.project.moveClips([fixture.id(0), fixture.id(1)], by: .zero, trackOffsets: [.video: 5])
        #expect(fixture.project.tracks.map(\.kind) == [.video, .video, .audio])
        #expect(fixture.project.tracks[1].clips.count == 2)
        // Moving past the first stays on the first.
        fixture.project.moveClips(Set(fixture.project.tracks[1].clips.map(\.id)), by: .zero, trackOffsets: [.video: -5])
        #expect(fixture.project.tracks[0].clips.count == 2)
    }
}

struct DetachAudioTests {
    @Test func splitsTheSoundOffOntoAnAudioTrack() throws {
        var fixture = TimelineFixture([(3, 1, 4)])
        fixture.project.tracks[0].update(fixture.id(0)) {
            $0.volume = Animatable(0.5)
            $0.effects = [Effect(.gain(Gain())), Effect(.mosaic(Mosaic()))]
        }
        let detached = fixture.project.detachAudio(from: fixture.id(0))
        let id = try #require(detached)
        #expect(fixture.project.tracks.map(\.kind) == [.video, .audio])
        let video = fixture.clips[0]
        let audio = try #require(fixture.project.tracks[1].clip(id: id))
        #expect(video.isAudioDetached)
        #expect(audio.mediaID == video.mediaID)
        #expect(audio.sourceRange == video.sourceRange)
        #expect(audio.timelineStart == video.timelineStart)
        #expect(audio.volume.value == 0.5)
        #expect(audio.effects.map(\.kind.isVideo) == [false])
        #expect(video.effects.map(\.kind.isVideo) == [true])
        // Once is all.
        #expect(!fixture.project.canDetachAudio(from: video.id))
        #expect(fixture.project.detachAudio(from: video.id) == nil)
    }

    @Test func usesTheFirstAudioTrackWithRoom() {
        var fixture = TimelineFixture([(0, 0, 4)])
        let busy = Clip(mediaID: fixture.video.id, sourceRange: range(0, 2), timelineStart: s(3))
        fixture.project.tracks += [Track(kind: .audio, clips: [busy]), Track(kind: .audio)]
        fixture.project.detachAudio(from: fixture.id(0))
        #expect(fixture.project.tracks.map(\.clips.count) == [1, 1, 1])
    }

    @Test func onlyVideoWithSoundCanBeDetached() {
        var fixture = TimelineFixture()
        let still = Clip(mediaID: fixture.image.id, sourceRange: range(0, 5))
        fixture.project.tracks[0].insert(still)
        #expect(!fixture.project.canDetachAudio(from: still.id))
        let silent = MediaItem(name: "silent", kind: .video, location: .package(path: "Media/silent"),
                               metadata: MediaMetadata(duration: s(5), naturalSize: CGSize(width: 10, height: 10)))
        fixture.project.media.append(silent)
        let clip = Clip(mediaID: silent.id, sourceRange: range(0, 5), timelineStart: s(5))
        fixture.project.tracks[0].insert(clip)
        #expect(fixture.project.detachAudio(from: clip.id) == nil)
    }
}

struct RangeRemovalTests {
    @Test func rippleRemovingARangeClosesItOnEveryUnlockedTrack() {
        let second = { (n: Int64) in CMTime(value: n, timescale: 1) }
        let video = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: second(10)))
        let music = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: second(10)))
        let locked = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: second(10)))
        var lockedTrack = Track(kind: .audio, clips: [locked])
        lockedTrack.isLocked = true
        var project = Project(tracks: [Track(kind: .video, clips: [video]), Track(kind: .audio, clips: [music]), lockedTrack])
        project.addMarker(at: second(8))
        project.removeRange(CMTimeRange(start: second(2), end: second(5)), ripple: true)
        #expect(project.tracks[0].clips.map(\.timelineRange) == [
            CMTimeRange(start: .zero, duration: second(2)), CMTimeRange(start: second(2), duration: second(5)),
        ])
        #expect(project.tracks[1].end == second(7))
        #expect(project.tracks[2].clips == [locked])
        #expect(project.markers.first?.time == second(5))
    }
}

struct ClipLinkingTests {
    private func second(_ n: Int64) -> CMTime { CMTime(value: n, timescale: 1) }

    private func fixture() -> (Project, video: Clip.ID, audio: Clip.ID, later: Clip.ID) {
        let item = MediaItem(
            name: "video", kind: .video, location: .package(path: "Media/video"),
            metadata: MediaMetadata(duration: second(20), naturalSize: CGSize(width: 1920, height: 1080), audioChannelCount: 2)
        )
        let first = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: .zero, duration: second(4)))
        let later = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: second(10), duration: second(4)), timelineStart: second(4))
        var project = Project(media: [item], tracks: [Track(kind: .video, clips: [first, later])])
        let audio = project.detachAudio(from: later.id)!
        return (project, later.id, audio, first.id)
    }

    @Test func detachedSoundIsLinkedAndStaysInSyncThroughASyncedRipple() {
        var (project, video, audio, first) = fixture()
        #expect(project.includingLinked([video]) == [video, audio])
        project.rippleDeleteClips([first], syncingTracks: true)
        #expect(project.location(of: video)?.clip.timelineStart == .zero)
        #expect(project.location(of: audio)?.clip.timelineStart == .zero)
        #expect(project.syncOffset(of: video) == nil)
    }

    @Test func showsHowFarLinkedClipsHaveSlipped() {
        var (project, video, audio, first) = fixture()
        project.rippleDeleteClips([first])
        #expect(project.syncOffset(of: audio) == second(4))
        project.unlinkClips([video])
        #expect(project.syncOffset(of: audio) == nil)
        #expect(project.includingLinked([video]) == [video])
    }

    @Test func trimmingAClipTrimsTheSoundLinkedToIt() {
        var (project, video, audio, _) = fixture()
        project.trimClip(video, edge: .end, to: second(6), style: .trim, followingLinks: true, syncingTracks: false)
        #expect(project.location(of: audio)?.clip.timelineRange.end == second(6))
    }
}

struct AudioFadeEditingTests {
    private func s(_ n: Int64) -> CMTime { CMTime(value: n, timescale: 1) }

    private func faded() -> (project: Project, id: Clip.ID) {
        let media = MediaItem(name: "A.mov", kind: .video, location: .package(path: "A.mov"),
                              metadata: MediaMetadata(duration: s(10), audioChannelCount: 2))
        var clip = Clip(mediaID: media.id, sourceRange: CMTimeRange(start: .zero, duration: s(10)))
        clip.audioFadeIn = s(2)
        clip.audioFadeOut = s(3)
        return (Project(media: [media], tracks: [Track(kind: .video, clips: [clip])]), clip.id)
    }

    @Test func detachedSoundTakesItsFades() throws {
        var (project, id) = faded()
        let audioID = project.detachAudio(from: id)
        let audio = try #require(audioID.flatMap { project.clip(id: $0)?.clip })
        #expect(audio.audioFadeIn == s(2) && audio.audioFadeOut == s(3))
        let picture = try #require(project.clip(id: id)?.clip)
        #expect(picture.audioFadeIn == .zero && picture.audioFadeOut == .zero)
    }

    @Test func detachedSoundSkipsLockedTracks() throws {
        var (project, id) = faded()
        project.tracks.append(Track(kind: .audio))
        project.tracks[1].isLocked = true
        let audioID = project.detachAudio(from: id)
        let track = try #require(audioID.flatMap { project.clip(id: $0)?.track })
        #expect(!track.isLocked)
        #expect(project.tracks.count == 3)
    }

    @Test func splittingAddsNoFadesAtTheCut() throws {
        var (project, id) = faded()
        let split = project.splitClip(id, at: s(5))
        let before = try #require(project.clip(id: id)?.clip)
        let after = try #require(split.flatMap { project.clip(id: $0)?.clip })
        #expect(before.audioFadeIn == s(2) && before.audioFadeOut == .zero)
        #expect(after.audioFadeIn == .zero && after.audioFadeOut == s(3))
    }
}

struct ClipClipboardTests {
    private func s(_ n: Int64) -> CMTime { CMTime(value: n, timescale: 1) }

    @Test func copiesOfTransitionsKeepTheirDirection() throws {
        let first = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: s(2)))
        let next = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: s(2)), timelineStart: s(2))
        var project = Project(tracks: [Track(kind: .video, clips: [first, next])])
        project.transitions = [ClipTransition(kind: .push, from: first.id, to: next.id, beforeCut: s(1), afterCut: s(1), direction: .up)]
        project.duplicateClips([first.id, next.id])
        #expect(project.transitions.map(\.direction) == [.up, .up])
    }

    @Test func pastesCopiesAtATimeOnTheSameTracksWithTheirTransition() throws {
        let first = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: s(2)))
        let next = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: s(2)), timelineStart: s(2))
        let audio = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: s(1)))
        var project = Project(tracks: [Track(kind: .video, clips: [first, next]), Track(kind: .audio, clips: [audio])])
        project.transitions = [ClipTransition(from: first.id, to: next.id, duration: s(1))]
        let clipboard = try #require(project.copyClips([first.id, next.id, audio.id]))
        let pasted = project.pasteClips(clipboard, at: s(10))
        #expect(pasted.count == 3)
        #expect(project.tracks.count == 2)
        #expect(project.tracks[0].clips.map(\.timelineStart) == [.zero, s(2), s(10), s(12)])
        #expect(project.tracks[1].clips.map(\.timelineStart) == [.zero, s(10)])
        #expect(project.transitions.count == 2)
        let decoded = try JSONDecoder().decode(ClipClipboard.self, from: JSONEncoder().encode(clipboard))
        #expect(decoded == clipboard)
    }

    @Test func duplicatesAfterTheSelection() {
        let clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: s(2)))
        var project = Project(tracks: [Track(kind: .video, clips: [clip])])
        let copies = project.duplicateClips([clip.id])
        #expect(project.location(of: copies[0])?.clip.timelineStart == s(2))
    }

    @Test func pastesEffectsAndTransformOntoOtherClips() {
        var source = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: s(2)), effects: [Effect(.colorCorrection(ColorCorrection()))])
        source.opacity = Animatable(0.5)
        let target = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: s(2)), timelineStart: s(2))
        var project = Project(tracks: [Track(kind: .video, clips: [source, target])])
        project.pasteAttributes([.videoEffects, .transform], from: source, to: [target.id])
        let pasted = project.location(of: target.id)!.clip
        #expect(pasted.effects.count == 1)
        #expect(pasted.effects[0].id != source.effects[0].id)
        #expect(pasted.opacity == Animatable(0.5))
    }
}
