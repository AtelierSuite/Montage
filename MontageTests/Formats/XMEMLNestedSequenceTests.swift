import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// Nested sequences in Final Cut Pro 7 XML, which writes one out in full
/// the first time it's used and by its ID after that.
struct XMEMLNestedSequenceTests {
    private func frames(_ count: Int64) -> CMTime {
        CMTime(value: count, timescale: 30)
    }

    private func clip(_ id: String, file: String, at start: Int = 0, _ kind: String = "video") -> String {
        """
        <clipitem id="\(id)"><name>\(file)</name><start>\(start)</start><end>\(start + 60)</end><in>0</in><out>60</out>
        <file id="\(file)"><name>\(file)</name><pathurl>\(file)</pathurl><media><\(kind)/></media></file></clipitem>
        """
    }

    private func nest(_ id: String, at start: Int, _ sequence: String) -> String {
        "<clipitem id=\"\(id)\"><name>Nest</name><start>\(start)</start><end>\(start + 60)</end><in>0</in><out>60</out>\(sequence)</clipitem>"
    }

    private var inner: String {
        """
        <sequence id="s2"><name>Inner</name><rate><timebase>30</timebase></rate><media>
        <video><track>\(clip("v", file: "a.mov"))</track></video>
        <audio><track>\(clip("m", file: "music.wav", "audio"))</track></audio></media></sequence>
        """
    }

    private func read(video: String, audio: String = "") throws -> ImportedProject {
        try ProjectInterchange.read(Data("""
            <xmeml version="4"><sequence id="s1"><name>S</name><rate><timebase>30</timebase></rate><media>
            <video><track>\(video)</track></video><audio><track>\(audio)</track></audio></media></sequence></xmeml>
            """.utf8))
    }

    private func starts(_ kind: Track.Kind, in imported: ImportedProject) -> [CMTime] {
        imported.project.tracks.filter { $0.kind == kind }.flatMap(\.clips).map(\.timelineStart).sorted()
    }

    @Test func bringsInASequenceUsedAgainByItsID() throws {
        let reference = "<sequence id=\"s2\"/>"
        let imported = try read(
            video: nest("n1", at: 0, inner) + nest("n2", at: 300, reference),
            audio: nest("n3", at: 0, reference) + nest("n4", at: 300, reference)
        )
        #expect(starts(.video, in: imported) == [.zero, frames(300)])
        #expect(starts(.audio, in: imported) == [.zero, frames(300)])
    }

    @Test func bringsInTheSoundOfASequenceWithNoAudioItemsOfItsOwn() throws {
        let imported = try read(video: nest("n1", at: 0, inner) + nest("n2", at: 300, inner))
        #expect(starts(.audio, in: imported) == [.zero, frames(300)])
    }

    @Test func aSequenceInsideItselfEnds() throws {
        let looped = """
            <sequence id="s2"><rate><timebase>30</timebase></rate><media><video>
            <track>\(clip("v", file: "a.mov"))</track><track>\(nest("n2", at: 0, "<sequence id=\"s2\"/>"))</track>
            </video></media></sequence>
            """
        #expect(try starts(.video, in: read(video: nest("n1", at: 0, looped))) == [.zero])
    }

    @Test func reportsASequenceThatIsntInTheFile() throws {
        let imported = try read(video: nest("n1", at: 30, "<sequence id=\"gone\"/>"))
        #expect(imported.report.items.contains { $0.issue == .setting(name: "Nested sequence") && $0.time == frames(30) })
    }
}
