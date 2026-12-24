import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

struct TransitionStyleTests {
    static let styles: [TransitionStyle] = [
        .crossDissolve, TransitionStyle(kind: .fadeThroughBlack), TransitionStyle(kind: .fadeThroughWhite),
    ] + [ClipTransition.Kind.wipe, .push, .slide].flatMap { kind in
        ClipTransition.Direction.allCases.map { TransitionStyle(kind: kind, direction: $0) }
    }

    static func project(with style: TransitionStyle) -> Project {
        func video(_ name: String) -> MediaItem {
            MediaItem(name: name, kind: .video, location: .package(path: "Media/\(name)"), metadata: MediaMetadata(
                duration: CMTime(value: 20, timescale: 1), naturalSize: CGSize(width: 1920, height: 1080), nominalFrameRate: 30,
                audioChannelCount: 2, audioSampleRate: 48000
            ))
        }
        func seconds(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 1) }
        let a = video("A.mov"), b = video("B.mov")
        let first = Clip(mediaID: a.id, sourceRange: CMTimeRange(start: seconds(1), duration: seconds(3)))
        let second = Clip(mediaID: b.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(3)), timelineStart: seconds(3))
        return Project(media: [a, b], tracks: [Track(kind: .video, clips: [first, second])], transitions: [
            ClipTransition(kind: style.kind, from: first.id, to: second.id, beforeCut: CMTime(value: 1, timescale: 2),
                           afterCut: CMTime(value: 1, timescale: 2), direction: style.direction),
        ])
    }

    static let resolver = MediaResolver { URL(fileURLWithPath: "/Volumes/Media").appending(path: $0.name) }

    @Test(arguments: styles) func comesBackFromEveryFormat(style: TransitionStyle) throws {
        let project = Self.project(with: style)
        for data in [
            ProjectInterchange.fcpxml(for: project, named: "Cut", mediaResolver: Self.resolver),
            ProjectInterchange.otio(for: project, named: "Cut", mediaResolver: Self.resolver),
            ProjectInterchange.edl(for: project, named: "Cut", mediaResolver: Self.resolver),
        ] {
            let back = try ProjectInterchange.read(data).project
            let placed = try #require(back.placedTransitions().first?.transition)
            #expect(TransitionStyle(placed.transition) == style)
            #expect(placed.beforeCut == CMTime(value: 1, timescale: 2) && placed.afterCut == CMTime(value: 1, timescale: 2))
        }
    }

    @Test func readsOtherEditorsNames() {
        #expect(TransitionStyle(named: "Dip To White") == TransitionStyle(kind: .fadeThroughWhite))
        #expect(TransitionStyle(named: "Edge Wipe") == TransitionStyle(kind: .wipe, direction: .right))
        #expect(TransitionStyle(named: "Push Up") == TransitionStyle(kind: .push, direction: .up))
        #expect(TransitionStyle(named: "Clock Wipe") == nil)
        #expect(TransitionStyle(named: nil) == nil)
        #expect(TransitionStyle(wipeCode: 2) == TransitionStyle(kind: .wipe, direction: .down))
        #expect(TransitionStyle(wipeCode: 101) == nil)
    }

    @Test func readsFinalCutsSlide() throws {
        func style(_ type: String) throws -> TransitionStyle? {
            let filter = try MarkupElement.parse(Data("""
                <filter-video ref="r1" name="Slide"><param name="Type" key="5" value="\(type)"/><param name="Direction" key="4" value="2 (Right)"/></filter-video>
                """.utf8))
            return FCPXMLTransitionEffect.style(uid: FCPXMLTransitionEffect.slideUID, names: ["Slide"], parameters: filter.children("param"))
        }
        #expect(try style("0 (Slide In)") == TransitionStyle(kind: .slide, direction: .right))
        #expect(try style("2 (Slide Push)") == TransitionStyle(kind: .push, direction: .right))
        #expect(try style("1 (Slide Out)") == nil)
    }
}
