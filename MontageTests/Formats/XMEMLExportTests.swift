import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// Projects written as Final Cut Pro 7 XML and read back.
struct XMEMLExportTests {
    private func seconds(_ value: Int64, _ timescale: Int32 = 1) -> CMTime { CMTime(value: value, timescale: timescale) }

    private let resolver = MediaResolver { URL(fileURLWithPath: "/Volumes/My Media").appending(path: $0.name) }

    private func video(_ name: String, size: CGSize = CGSize(width: 1920, height: 1080), channels: Int = 2) -> MediaItem {
        MediaItem(name: name, kind: .video, location: .package(path: "Media/\(name)"), metadata: MediaMetadata(
            duration: seconds(20), naturalSize: size, nominalFrameRate: 30, audioChannelCount: channels, audioSampleRate: 48000
        ))
    }

    private func project(_ media: [MediaItem], _ tracks: [Track], frame: CMTime? = nil) -> Project {
        Project(settings: ProjectSettings(renderSize: CGSize(width: 1920, height: 1080), frameDuration: frame ?? seconds(1, 30)),
                media: media, tracks: tracks)
    }

    private func roundTrip(_ project: Project) throws -> ImportedProject {
        try ProjectInterchange.read(ProjectInterchange.xmeml(for: project, named: "Trip & Co", mediaResolver: resolver))
    }

    private func clip(_ item: MediaItem, from start: CMTime, for duration: CMTime, at time: CMTime) -> Clip {
        Clip(mediaID: item.id, sourceRange: CMTimeRange(start: start, duration: duration), timelineStart: time)
    }

    @Test func bringsBackTracksClipsAndSettings() throws {
        let a = video("A clip.mov"), b = video("B.mov", size: CGSize(width: 1280, height: 720)), c = video("C.mov", channels: 0)
        let music = MediaItem(name: "Music.wav", kind: .audio, location: .package(path: "Media/Music.wav"), metadata: MediaMetadata(
            duration: seconds(60), audioChannelCount: 2, audioSampleRate: 48000
        ))
        var first = clip(a, from: seconds(1), for: seconds(4), at: .zero)
        first.volume = Animatable(0.5)
        first.crop = ClipCrop(left: 0.25, bottom: 0.1)
        first.blendMode = .screen
        var pan = Pan()
        pan.position = Animatable(-0.5)
        first.effects = [Effect(.pan(pan))]
        var second = clip(b, from: seconds(2), for: seconds(3), at: seconds(5))
        second.opacity = Animatable(1, keyframes: [Keyframe(time: .zero, value: 0), Keyframe(time: seconds(1), value: 1)])
        second.transform.scale = Animatable(0.5)
        second.transform.rotation = Animatable(30)
        second.transform.position = Animatable(CGPoint(x: 0.25, y: 0.75))
        let third = clip(c, from: .zero, for: seconds(2), at: seconds(1))
        var song = clip(music, from: seconds(10), for: seconds(6), at: seconds(1))
        song.audioFadeIn = seconds(1)
        var project = project([a, b, c, music], [
            Track(kind: .video, clips: [first, second]), Track(kind: .video, clips: [third], isHidden: true),
            Track(kind: .audio, clips: [song], isMuted: true),
        ])
        project.markers = [Marker(time: seconds(3), name: "Look")]

        let imported = try roundTrip(project)
        #expect(imported.name == "Trip & Co")
        #expect(imported.project.settings == project.settings)
        let tracks = imported.project.tracks
        #expect(tracks.map(\.kind) == [.video, .video, .audio])
        #expect(tracks.map(\.isHidden) == [false, true, false])
        #expect(tracks.map(\.isMuted) == [false, false, true])
        #expect(imported.mediaSources.values.map(\.path).sorted().first == "/Volumes/My Media/A clip.mov")
        let one = tracks[0].clips[0], two = tracks[0].clips[1], tune = tracks[2].clips[0]
        #expect(one.sourceRange == first.sourceRange && one.timelineRange == first.timelineRange)
        #expect(!one.isAudioDetached)
        #expect(one.volume.value == 0.5 && one.blendMode == .screen)
        #expect(abs(one.crop.left.value - 0.25) < 1e-6 && abs(one.crop.bottom.value - 0.1) < 1e-6)
        #expect(one.effects.map(\.kind) == first.effects.map(\.kind))
        #expect(two.sourceRange == second.sourceRange && two.timelineRange == second.timelineRange)
        #expect(two.opacity.keyframes.map(\.time) == [.zero, seconds(1)] && two.opacity.keyframes.map(\.value) == [0, 1])
        #expect(abs(two.transform.scale.value - 0.5) < 1e-6 && two.transform.rotation.value == 30)
        #expect(abs(two.transform.position.value.x - 0.25) < 1e-6 && abs(two.transform.position.value.y - 0.75) < 1e-6)
        #expect(tune.sourceRange == song.sourceRange && tune.timelineRange == song.timelineRange)
        #expect(tune.volume.value(at: seconds(1, 2)) == 0.5 && tune.volume.value(at: seconds(3)) == 1)
        #expect(imported.project.markers.map(\.name) == ["Look"] && imported.project.markers.map(\.time) == [seconds(3)])
        #expect(imported.report.isEmpty)
    }

    @Test func bringsBackSpeedsAtNTSCRates() throws {
        let a = video("A.mov")
        let frame = seconds(1001, 30000)
        var fast = clip(a, from: CMTimeMultiply(frame, multiplier: 60), for: CMTimeMultiply(frame, multiplier: 120), at: .zero)
        fast.speed = try #require(ClipSpeed(media: 2, timeline: 1))
        let imported = try roundTrip(project([a], [Track(kind: .video, clips: [fast])], frame: frame))
        let clip = try #require(imported.project.tracks.first?.clips.first)
        #expect(imported.project.settings.frameDuration == frame)
        #expect(clip.speed == fast.speed && clip.sourceRange == fast.sourceRange && clip.timelineRange == fast.timelineRange)
    }

    @Test(arguments: [
        TransitionStyle(kind: .crossDissolve), TransitionStyle(kind: .fadeThroughBlack), TransitionStyle(kind: .fadeThroughWhite),
        TransitionStyle(kind: .wipe, direction: .up), TransitionStyle(kind: .push, direction: .right), TransitionStyle(kind: .slide),
    ])
    func bringsBackTransitions(_ style: TransitionStyle) throws {
        let a = video("A.mov"), b = video("B.mov")
        let first = clip(a, from: seconds(1), for: seconds(4), at: .zero), second = clip(b, from: seconds(2), for: seconds(3), at: seconds(4))
        let third = clip(a, from: seconds(8), for: seconds(3), at: seconds(7))
        var project = project([a, b], [Track(kind: .video, clips: [first, second, third])])
        project.transitions = [
            ClipTransition(kind: style.kind, from: first.id, to: second.id, beforeCut: seconds(1, 3), afterCut: seconds(1), direction: style.direction),
            ClipTransition(kind: .crossDissolve, from: second.id, to: third.id, duration: seconds(1)),
        ]
        let imported = try roundTrip(project)
        let clips = try #require(imported.project.tracks.first?.clips)
        #expect(imported.project.tracks.count == 1)
        #expect(clips.map(\.timelineRange) == [first, second, third].map(\.timelineRange))
        #expect(clips.map(\.sourceRange) == [first, second, third].map(\.sourceRange))
        #expect(clips.allSatisfy { !$0.isAudioDetached })
        let transitions = imported.project.placedTransitions(on: imported.project.tracks[0])
        #expect(transitions.map { TransitionStyle($0.transition) } == [style, .crossDissolve])
        #expect(transitions.first?.beforeCut == seconds(1, 3) && transitions.first?.afterCut == seconds(1))
        #expect(imported.report.isEmpty)
    }

    @Test func bringsBackCrossfadesBetweenSounds() throws {
        let music = MediaItem(name: "Music.wav", kind: .audio, location: .package(path: "Media/Music.wav"), metadata: MediaMetadata(
            duration: seconds(60), audioChannelCount: 2, audioSampleRate: 48000
        ))
        let first = clip(music, from: seconds(1), for: seconds(4), at: .zero), second = clip(music, from: seconds(20), for: seconds(4), at: seconds(4))
        var project = project([music], [Track(kind: .audio, clips: [first, second])])
        project.transitions = [ClipTransition(from: first.id, to: second.id, duration: seconds(1))]
        for data in [
            ProjectInterchange.xmeml(for: project, named: "X", mediaResolver: resolver),
            ProjectInterchange.otio(for: project, named: "X", mediaResolver: resolver),
            ProjectInterchange.fcpxml(for: project, named: "X", mediaResolver: resolver),
        ] {
            let imported = try ProjectInterchange.read(data)
            #expect(imported.project.tracks.map(\.kind) == [.audio])
            #expect(imported.project.placedTransitions().count == 1)
            #expect(imported.report.isEmpty)
        }
    }

    /// With no media past the cut, a transition reaches only as far as there is some.
    @Test func keepsTransitionsWithinTheirMedia() throws {
        let a = video("A.mov"), b = video("B.mov")
        let first = clip(a, from: seconds(16), for: seconds(4), at: .zero), second = clip(b, from: .zero, for: seconds(3), at: seconds(4))
        var project = project([a, b], [Track(kind: .video, clips: [first, second])])
        project.transitions = [ClipTransition(from: first.id, to: second.id, duration: seconds(1))]
        let imported = try roundTrip(project)
        #expect(imported.project.placedTransitions().isEmpty)
        #expect(imported.project.tracks[0].clips.map(\.sourceRange) == [first.sourceRange, second.sourceRange])
        let report = ProjectInterchange.exportReport(for: project, as: .xmeml, mediaResolver: resolver)
        #expect(report.items.contains { $0.issue == .leftOut(.transition(name: "Cross Dissolve")) })
    }
}
