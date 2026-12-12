import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// Interchange files made to break the readers: numbers past what a time
/// can hold, references that loop, and nesting too deep to walk.
struct InterchangeRobustnessTests {
    @Test func refusesTimesTooLargeToHold() {
        #expect(InterchangeTime.parse("1e300s") == nil)
        #expect(InterchangeTime.parse("-9223372036854775808/1s") == CMTime(value: .min, timescale: 1))
        #expect(InterchangeTime.parse("9223372036854775807/9223372036854775807s") == CMTime(value: 1, timescale: 1))
        let ntsc = InterchangeTime.frameDuration(timebase: 30, ntsc: true)
        #expect(InterchangeTime.frames(Int64.max / 2, frameDuration: ntsc) == nil)
        #expect(InterchangeTime.frameDuration(timebase: Int64.max / 10, ntsc: true) == CMTime(value: 1, timescale: 30))
    }

    @Test func readsHugeFrameCountsWithoutCrashing() throws {
        let xml = """
            <xmeml version="4"><sequence><name>S</name><rate><timebase>9223372036854775807</timebase><ntsc>TRUE</ntsc></rate>
            <media><video><track><clipitem id="c1"><name>A</name><start>0</start><end>9223372036854775807</end>
            <in>9223372036854775000</in><out>9223372036854775807</out><file id="f1"><name>a.mov</name><pathurl>a.mov</pathurl>
            <media><video/></media></file></clipitem></track></video></media></sequence></xmeml>
            """
        _ = try ProjectInterchange.read(Data(xml.utf8))
    }

    @Test func readsHugeLanesWithoutCrashing() throws {
        let xml = """
            <fcpxml version="1.11"><resources><format id="r1" frameDuration="1/30s" width="1920" height="1080"/>
            <asset id="a1" name="A" start="0s" duration="10s" hasVideo="1" format="r1"><media-rep kind="original-media" src="a.mov"/></asset>
            </resources><library><event><project name="P"><sequence format="r1" tcStart="0s"><spine>
            <asset-clip ref="a1" offset="0s" start="0s" duration="5s">
            <asset-clip ref="a1" lane="9223372036854775807" offset="0s" start="0s" duration="1s"/>
            <spine lane="-9223372036854775807" offset="0s"><asset-clip ref="a1" lane="-9223372036854775807" offset="0s" start="0s" duration="1s"/></spine>
            </asset-clip></spine></sequence></project></event></library></fcpxml>
            """
        _ = try ProjectInterchange.read(Data(xml.utf8))
    }

    @Test func stopsAtCompoundClipsThatContainThemselves() throws {
        let xml = """
            <fcpxml version="1.11"><resources><format id="r1" frameDuration="1/30s" width="1920" height="1080"/>
            <asset id="a1" name="A" start="0s" duration="10s" hasVideo="1" format="r1"><media-rep kind="original-media" src="a.mov"/></asset>
            <media id="m1" name="Loop"><sequence format="r1" tcStart="0s"><spine>
            <asset-clip ref="a1" offset="0s" start="0s" duration="1s"/>
            <ref-clip ref="m1" offset="1s" start="0s" duration="2s"/>
            </spine></sequence></media>
            <media id="m2" name="Cam"><multicam format="r1"><mc-angle angleID="x">
            <mc-clip ref="m2" offset="0s" start="0s" duration="2s"/></mc-angle></multicam></media>
            </resources><library><event><project name="P"><sequence format="r1" tcStart="0s"><spine>
            <ref-clip ref="m1" offset="0s" start="0s" duration="3s"/>
            <mc-clip ref="m2" offset="3s" start="0s" duration="2s"/>
            </spine></sequence></project></event></library></fcpxml>
            """
        let imported = try ProjectInterchange.read(Data(xml.utf8))
        #expect(imported.project.tracks.flatMap(\.clips).count == 1)
    }

    @Test func refusesNestingTooDeepToWalk() {
        let depth = 100_000
        let xml = "<fcpxml>" + String(repeating: "<a>", count: depth) + String(repeating: "</a>", count: depth) + "</fcpxml>"
        #expect(throws: InterchangeError.self) { try ProjectInterchange.read(Data(xml.utf8)) }
    }

    @Test func refusesGzippedXMLThatExpandsPastTheLimit() throws {
        let xml = Data(("<xmeml version=\"4\">" + String(repeating: " ", count: 20_000) + "</xmeml>").utf8)
        let gzipped = PremiereFixtures.gzip(xml)
        #expect(throws: InterchangeError.tooLarge) { try ProjectInterchange.decompressedXML(gzipped, limit: 10_000) }
        #expect(try ProjectInterchange.decompressedXML(gzipped, limit: xml.count) == xml)
    }

    @Test func refusesAGzippedTimelineThatExpandsPastTheLimit() throws {
        let xml = Data(("<xmeml version=\"4\">" + String(repeating: " ", count: 20_000) + "</xmeml>").utf8)
        let gzipped = PremiereFixtures.gzip(xml)
        #expect(throws: InterchangeError.tooLarge) {
            try ProjectInterchange.read(gzipped, baseURL: nil, xmlLimit: 10_000)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func readsCompoundClipsUsedManyTimesOverAtEveryLevel() throws {
        let levels = 12
        let media = (0..<levels).map { level in
            let inside = level == levels - 1
                ? "<asset-clip ref=\"a1\" offset=\"0s\" start=\"0s\" duration=\"1s\"/>"
                : (0..<4).map { "<ref-clip ref=\"m\(level + 1)\" offset=\"\($0)s\" start=\"0s\" duration=\"1s\"/>" }.joined()
            return "<media id=\"m\(level)\" name=\"M\(level)\"><sequence format=\"r1\" tcStart=\"0s\"><spine>\(inside)</spine></sequence></media>"
        }.joined()
        let xml = """
            <fcpxml version="1.11"><resources><format id="r1" frameDuration="1/30s" width="1920" height="1080"/>
            <asset id="a1" name="A" start="0s" duration="10s" hasVideo="1" format="r1"><media-rep kind="original-media" src="a.mov"/></asset>
            \(media)</resources><library><event><project name="P"><sequence format="r1" tcStart="0s"><spine>
            <ref-clip ref="m0" offset="0s" start="0s" duration="4s"/>
            </spine></sequence></project></event></library></fcpxml>
            """
        let imported = try ProjectInterchange.read(Data(xml.utf8))
        let clips = imported.project.tracks.flatMap(\.clips).count
        #expect(clips > 0)
        #expect(clips <= ProjectInterchange.maximumNestedExpansions)
    }
}
