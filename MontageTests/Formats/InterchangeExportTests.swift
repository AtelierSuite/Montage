import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// What the exports make of a clip's blend mode and fit, tracks turned
/// off, masked effects and transitions on tracks above the first.
struct InterchangeExportTests {
    private func seconds(_ value: Int64, _ timescale: Int32 = 1) -> CMTime {
        CMTime(value: value, timescale: timescale)
    }

    private let resolver = MediaResolver { URL(fileURLWithPath: "/Volumes/Media").appending(path: $0.name) }

    private func video(_ name: String) -> MediaItem {
        MediaItem(name: name, kind: .video, location: .package(path: "Media/\(name)"), metadata: MediaMetadata(
            duration: seconds(20), naturalSize: CGSize(width: 1280, height: 720), nominalFrameRate: 30,
            audioChannelCount: 2, audioSampleRate: 48000
        ))
    }

    private struct Fixture {
        var project: Project
        var blended: Clip.ID
        var upperA: Clip.ID
        var upperB: Clip.ID
    }

    private func fixture() -> Fixture {
        let a = video("A.mov"), b = video("B.mov"), c = video("C.mov")
        var base = Clip(mediaID: a.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(6)))
        base.blendMode = .multiply
        base.fit = .fill
        base.effects = [Effect(.mosaic(Mosaic()), mask: Mask(.ellipse, center: CGPoint(x: 0.4, y: 0.5)))]
        let upperA = Clip(mediaID: b.id, sourceRange: CMTimeRange(start: seconds(1), duration: seconds(3)), timelineStart: seconds(1))
        let upperB = Clip(mediaID: c.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(2)), timelineStart: seconds(4))
        let hidden = Clip(mediaID: c.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(2)))
        let muted = Clip(mediaID: a.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(2)))
        var project = Project(
            settings: ProjectSettings(renderSize: CGSize(width: 1920, height: 1080), frameDuration: seconds(1, 30)),
            media: [a, b, c],
            tracks: [
                Track(kind: .video, clips: [base]), Track(kind: .video, clips: [upperA, upperB]),
                Track(kind: .video, clips: [hidden], isHidden: true), Track(kind: .audio, clips: [muted], isMuted: true),
            ]
        )
        project.transitions = [ClipTransition(from: upperA.id, to: upperB.id, beforeCut: seconds(1, 2), afterCut: seconds(1, 2))]
        return Fixture(project: project, blended: base.id, upperA: upperA.id, upperB: upperB.id)
    }

    @Test func openTimelineIOCarriesThemAll() throws {
        let fixture = fixture()
        let data = ProjectInterchange.otio(for: fixture.project, named: "Export", mediaResolver: resolver)
        let imported = try ProjectInterchange.read(data)
        let tracks = imported.project.tracks
        let base = try #require(tracks.flatMap(\.clips).first { $0.blendMode == .multiply })
        #expect(base.fit == .fill)
        #expect(base.effects.first?.mask?.shape == .ellipse)
        #expect(tracks.filter { $0.kind == .video }.map(\.isHidden) == [false, false, true])
        #expect(tracks.filter { $0.kind == .audio }.contains { $0.isMuted })
        let transition = try #require(imported.project.placedTransitions().first)
        #expect(transition.trackIndex == 1)
        #expect(transition.transition.beforeCut == seconds(1, 2) && transition.transition.afterCut == seconds(1, 2))
    }

    /// Final Cut's transitions only join clips in a storyline: those above
    /// the first track go out in a storyline of their own.
    @Test func finalCutKeepsTransitionsOnEveryTrack() throws {
        var fixture = fixture()
        let xml = String(decoding: ProjectInterchange.fcpxml(for: fixture.project, named: "Export", mediaResolver: resolver), as: UTF8.self)
        #expect(xml.components(separatedBy: "<transition").count == 2)
        #expect(xml.contains("<spine lane=\"1\""))

        let second = Clip(mediaID: fixture.project.media[1].id, sourceRange: CMTimeRange(start: .zero, duration: seconds(2)),
                          timelineStart: seconds(6))
        let first = try #require(fixture.project.tracks[0].clips.first)
        fixture.project.tracks[0] = Track(kind: .video, clips: [first, second])
        fixture.project.transitions.append(ClipTransition(from: first.id, to: second.id, duration: seconds(1)))
        let withPrimary = String(decoding: ProjectInterchange.fcpxml(for: fixture.project, named: "Export", mediaResolver: resolver), as: UTF8.self)
        #expect(withPrimary.components(separatedBy: "<transition").count == 3)
    }
}
