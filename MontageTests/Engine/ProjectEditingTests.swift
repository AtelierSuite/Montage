import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

struct ProjectEditingTests {
    private func item(_ kind: MediaItem.Kind, seconds: Int64 = 10) -> MediaItem {
        MediaItem(name: "\(kind)", kind: kind, location: .package(path: "Media/\(kind)"),
                  metadata: MediaMetadata(duration: kind == .image ? .zero : CMTime(value: seconds, timescale: 1)))
    }

    @Test func addsVideoToANewVideoTrackBeforeTheAudioTracks() throws {
        let video = item(.video)
        var project = Project(media: [video], tracks: [Track(kind: .audio)])
        let appended = project.appendClip(of: video.id)
        let id = try #require(appended)
        #expect(project.tracks.map(\.kind) == [.video, .audio])
        #expect(project.tracks[0].clips.map(\.id) == [id])
        #expect(project.tracks[0].clips[0].sourceRange == CMTimeRange(start: .zero, duration: CMTime(value: 10, timescale: 1)))
    }

    @Test func appendsAfterWhatsOnTheTrack() {
        let video = item(.video, seconds: 3)
        let image = item(.image)
        var project = Project(media: [video, image])
        project.appendClip(of: video.id)
        project.appendClip(of: image.id)
        #expect(project.tracks.count == 1)
        let clips = project.tracks[0].clips
        #expect(clips.map(\.timelineStart) == [.zero, CMTime(value: 3, timescale: 1)])
        #expect(clips[1].duration == Project.defaultImageDuration)
    }

    @Test func addsAudioToTheFirstAudioTrack() {
        let audio = item(.audio)
        var project = Project(media: [audio], tracks: [Track(kind: .video), Track(kind: .audio), Track(kind: .audio)])
        project.appendClip(of: audio.id)
        #expect(project.tracks[1].clips.count == 1)
        #expect(project.tracks[2].clips.isEmpty)
    }

    @Test func doesNothingForMediaNotInTheProject() {
        var project = Project()
        #expect(project.appendClip(of: UUID()) == nil)
        #expect(project.tracks.isEmpty)
    }

    @Test func removingMediaRemovesItsClips() {
        let kept = item(.video)
        let removed = item(.audio)
        var project = Project(media: [kept, removed])
        project.appendClip(of: kept.id)
        project.appendClip(of: removed.id)
        project.appendClip(of: removed.id)
        project.removeMedia([removed.id])
        #expect(project.media == [kept])
        #expect(project.tracks.flatMap(\.clips).map(\.mediaID) == [kept.id])
    }

    @Test func renamesATrack() {
        let track = Track(kind: .video)
        var project = Project(tracks: [track, Track(kind: .audio)])
        project.renameTrack(track.id, to: "  B-Roll ")
        #expect(project.tracks.map(\.name) == ["B-Roll", nil])
        project.renameTrack(track.id, to: " ")
        #expect(project.tracks[0].name == nil)
    }

    @Test func hidesAndShowsATrack() {
        let video = Track(kind: .video, isHidden: true)
        let other = Track(kind: .video)
        var project = Project(tracks: [video, other])
        project.setTrackHidden(video.id, false)
        #expect(project.tracks.map(\.isHidden) == [false, false])
        project.setTrackHidden(other.id, true)
        #expect(project.tracks.map(\.isHidden) == [false, true])
        project.setTrackHidden(UUID(), false)
        #expect(project.tracks.map(\.isHidden) == [false, true])
    }

    @Test func mutesAndUnmutesATrack() {
        let audio = Track(kind: .audio, isMuted: true)
        var project = Project(tracks: [Track(kind: .video), audio])
        project.setTrackMuted(audio.id, false)
        #expect(project.tracks.map(\.isMuted) == [false, false])
        project.setTrackMuted(project.tracks[0].id, true)
        #expect(project.tracks.map(\.isMuted) == [true, false])
        #expect(project.tracks.map(\.isHidden) == [false, false])
    }

    @Test func keepsATracksHiddenAndMutedThroughCoding() throws {
        var project = Project(tracks: [Track(kind: .video)])
        project.setTrackHidden(project.tracks[0].id, true)
        project.setTrackMuted(project.tracks[0].id, true)
        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(decoded.tracks.first?.isHidden == true)
        #expect(decoded.tracks.first?.isMuted == true)
    }

    @Test func keepsATracksNameThroughCoding() throws {
        let named = Track(kind: .audio, name: "Dialogue")
        let decoded = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(named))
        #expect(decoded.name == "Dialogue")
        let unnamed = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(Track(kind: .video)))
        #expect(unnamed.name == nil)
    }
}

struct TrackManagementTests {
    private func project() -> (Project, [Track.ID]) {
        let first = Track(kind: .video, clips: [Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: CMTime(value: 2, timescale: 1)))])
        let second = Track(kind: .video)
        let audio = Track(kind: .audio)
        return (Project(tracks: [first, second, audio]), [first.id, second.id, audio.id])
    }

    @Test func movesTracksWithinTheirKind() {
        var (project, ids) = project()
        project.moveTrack(ids[0], by: 1)
        #expect(project.tracks.map(\.id) == [ids[1], ids[0], ids[2]])
        project.moveTrack(ids[0], by: 5)
        #expect(project.tracks.map(\.id) == [ids[1], ids[0], ids[2]])
        #expect(!project.canMoveTrack(ids[2], by: -1))
    }

    @Test func removesTracksAndEmptyTracks() {
        var (project, ids) = project()
        project.removeEmptyTracks()
        #expect(project.tracks.map(\.id) == [ids[0]])
        project.removeTrack(ids[0])
        #expect(project.tracks.isEmpty)
    }

    @Test func lockedTracksIgnoreEdits() throws {
        var (project, ids) = project()
        let clip = project.tracks[0].clips[0]
        project.setTrackLocked(ids[0], true)
        #expect(project.isClipLocked(clip.id))
        project.removeClips([clip.id])
        project.moveClips([clip.id], by: CMTime(value: 1, timescale: 1))
        #expect(project.trimClip(clip.id, edge: .end, to: CMTime(value: 1, timescale: 1)) == nil)
        #expect(project.splitClip(clip.id, at: CMTime(value: 1, timescale: 1)) == nil)
        #expect(project.tracks[0].clips == [clip])
        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(decoded.tracks[0].isLocked)
    }

    @Test func soloingLeavesOtherTracksOut() {
        var (project, ids) = project()
        project.setTrackSolo(ids[2], true)
        #expect(project.soloState == (true, false))
        #expect(project.tracks[0].isSeen(videoSoloed: project.soloState.video))
        #expect(!project.tracks[0].isHeard(anySoloed: project.soloState.any))
        #expect(project.tracks[2].isHeard(anySoloed: project.soloState.any))
    }
}
