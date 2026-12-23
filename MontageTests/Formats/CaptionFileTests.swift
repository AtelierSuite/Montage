import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

struct CaptionFileTests {
    private let frames = FrameTime(frameDuration: CMTime(value: 1, timescale: 25))

    private func read(_ text: String) throws -> [Caption] {
        try CaptionFile.read(Data(text.utf8), frames: frames)
    }

    private func range(_ start: Int64, _ end: Int64) -> CMTimeRange {
        CMTimeRange(start: CMTime(value: start, timescale: 1000), end: CMTime(value: end, timescale: 1000))
    }

    @Test func readsSubRip() throws {
        let captions = try read("""
        \u{FEFF}1\r
        00:00:01,000 --> 00:00:02,520\r
        <i>Hello</i> there\r
        {\\an8}second line\r
        \r
        2\r
        01:00:03,000 --> 01:00:04,000 X1:10 Y1:20\r
        a < b & 3 > 2\r
        3
        01:00:05,000 --> 01:00:06,000
        No blank line before

        4
        01:00:07,000 --> 01:00:07,000
        No time at all
        """)
        #expect(captions.map(\.text) == ["Hello there\nsecond line", "a < b & 3 > 2", "No blank line before"])
        #expect(captions.map(\.timelineRange) == [range(1000, 2520), range(3_603_000, 3_604_000), range(3_605_000, 3_606_000)])
    }

    @Test func readsWebVTT() throws {
        let captions = try read("""
        WEBVTT - Title
        Kind: captions

        STYLE
        ::cue { color: red }

        NOTE 00:00.000 --> 00:01.000
        isn't a caption

        intro
        00:01.000 --> 00:02.000 line:0 align:start
        <v Ann>One &amp;lt; <c.loud>two</c> <00:01.500>three

        100:00:01.000 --> 100:00:02.000
        Late
        """)
        #expect(captions.map(\.text) == ["One &lt; two three", "Late"])
        #expect(captions.map(\.timelineRange) == [range(1000, 2000), range(360_001_000, 360_002_000)])
    }

    @Test func readsOtherEncodings() throws {
        let text = "1\n00:00:01,000 --> 00:00:02,000\n字幕のテスト、日本語です。\n"
        for encoding in [String.Encoding.utf16, .shiftJIS] {
            let data = try #require(text.data(using: encoding))
            #expect(try CaptionFile.read(data, frames: frames).map(\.text) == ["字幕のテスト、日本語です。"])
        }
    }

    @Test func filesWithoutCaptionsAreRefused() {
        #expect(throws: CaptionFile.ReadError.self) { try read("") }
        #expect(throws: CaptionFile.ReadError.self) { try read("Just some notes --> none\n99:99 --> x\n") }
    }

    @Test(arguments: CaptionFile.allCases)
    func writesWhatItReads(file: CaptionFile) throws {
        let captions = [
            Caption(timelineRange: range(40, 1000), text: "One <b>\n\nTwo & three"), Caption(timelineRange: range(1000, 2000), text: ""),
            Caption(timelineRange: range(3_661_480, 3_662_000), text: "字幕"),
        ]
        let data = file.write(captions)
        let read = try CaptionFile.read(data, frames: frames)
        #expect(read.map(\.timelineRange) == [captions[0], captions[2]].map(\.timelineRange))
        #expect(read.map(\.text) == [file == .vtt ? "One <b>\nTwo & three" : "One\nTwo & three", "字幕"])
        #expect(String(decoding: data, as: UTF8.self).contains(file == .srt ? "01:01:01,480 -->" : "01:01:01.480 -->"))
    }
}
