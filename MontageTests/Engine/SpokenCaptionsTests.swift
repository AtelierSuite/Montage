import AVFoundation
import CoreMedia
import Foundation
@testable import MontageEngine
import Speech
import Testing

struct SpokenCaptionsTests {
    private let frames = FrameTime(frameDuration: CMTime(value: 1, timescale: 30))

    private func words(_ list: [(String, Double, Double)]) -> [SpokenWord] {
        list.map { SpokenWord(text: $0, timeRange: CMTimeRange(
            start: CMTime(seconds: $1, preferredTimescale: 600), end: CMTime(seconds: $2, preferredTimescale: 600)
        )) }
    }

    @Test func breaksAtSentencesAndPauses() {
        let captions = SpokenCaptions.captions(from: words([
            ("Hello ", 0.5, 0.8), ("there", 0.8, 1.2), (". ", 1.2, 1.2), ("How ", 1.3, 1.5), ("are ", 1.5, 1.7), ("you", 1.7, 2.6),
            (" today?", 4, 4.5),
        ]), frames: frames)
        #expect(captions.map(\.text) == ["Hello there.", "How are you", "today?"])
        #expect(captions[0].timelineRange.start == CMTime(value: 15, timescale: 30))
        // Cut short by the next, or held long enough to read.
        #expect(captions[0].timelineRange.end == CMTime(value: 39, timescale: 30))
        #expect(captions[2].timelineRange.duration == CMTime(value: 1, timescale: 1))
    }

    @Test func breaksBeforeACaptionGetsTooLong() {
        let latin = SpokenCaptions.captions(from: words((0..<40).map { ("word ", Double($0) * 0.2, Double($0) * 0.2 + 0.2) }), frames: frames)
        #expect(latin.count > 3 && latin.allSatisfy { $0.text.count <= 64 })
        let japanese = SpokenCaptions.captions(from: words((0..<40).map { ("言葉", Double($0) * 0.1, Double($0) * 0.1 + 0.1) }), frames: frames)
        #expect(japanese.allSatisfy { $0.text.count <= 32 })
        for captions in [latin, japanese] {
            #expect(zip(captions, captions.dropFirst()).allSatisfy { $0.timelineRange.end <= $1.timelineRange.start })
        }
    }

    /// Only where the language's model is on the Mac already.
    @Test func hearsWhatsSaid() async throws {
        guard SpeechTranscriber.isAvailable, await SpeechTranscriber.installedLocales.contains(where: { $0.identifier == "en_US" }) else { return }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", url.path, "The quick brown fox jumps over the lazy dog. [[slnc 1500]] Montage makes captions from speech."]
        try say.run()
        say.waitUntilExit()
        let source = RenderSource(asset: AVURLAsset(url: url), renderSize: CGSize(width: 16, height: 16), frameDuration: frames.frameDuration)
        let words = try await SpeechTranscription.words(in: source, language: Locale(identifier: "en_US")) { _ in }
        let captions = SpokenCaptions.captions(from: words, frames: frames)
        #expect(captions.first?.text.lowercased().contains("quick brown fox") == true)
        #expect(captions.count == 2)
        #expect((captions.last?.timelineRange.start.seconds ?? 0) > 3)
    }
}
