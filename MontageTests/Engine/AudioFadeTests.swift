@preconcurrency import AVFoundation
import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

struct AudioFadeTests {
    private func second(_ n: Int64) -> CMTime { CMTime(value: n, timescale: 1) }

    @Test func fadesRampTheLevelAtEachEnd() throws {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: second(10)), volume: Animatable(0.5))
        clip.audioFadeIn = second(2)
        clip.audioFadeOut = second(3)
        let ramps = AudioFade.ramps(of: clip.ownAudioFades, over: clip.timelineRange)
        #expect(ramps.first == ParameterRamp(timeRange: CMTimeRange(start: .zero, end: second(2)), start: 0, end: 1))
        #expect(ramps.last == ParameterRamp(timeRange: CMTimeRange(start: second(7), end: second(10)), start: 1, end: 0))
        let decoded = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(decoded == clip)
    }

    @Test func aClipWithoutFadesHasNoRamps() {
        let clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: second(10)), volume: Animatable(0.5))
        #expect(AudioFade.ramps(of: clip.ownAudioFades, over: clip.timelineRange).isEmpty)
    }

    @Test func fadesNeverOverlap() {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: second(4)))
        clip.audioFadeIn = second(3)
        clip.audioFadeOut = second(3)
        #expect(clip.ownAudioFades.map(\.timelineRange.duration) == [second(3), second(1)])
    }
}

struct AudioCrossfadeTests {
    private func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }

    @Test func aDissolveOnAnAudioTrackPlaysBothClipsAcrossTheCut() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "AudioCrossfadeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "tone.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(48_000 * 4)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for index in 0..<Int(frames) { buffer.floatChannelData![0][index] = 0.5 * sin(Float(index) * 2 * .pi * 440 / 48_000) }
        try file.write(from: buffer)
        file.close()
        let item = MediaItem(
            name: "tone.caf", kind: .audio, location: .package(path: "tone.caf"),
            metadata: MediaMetadata(duration: seconds(4), audioChannelCount: 1, audioSampleRate: 48_000)
        )
        let outgoing = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(1), duration: seconds(1)))
        let incoming = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(1), duration: seconds(1)), timelineStart: seconds(1))
        var project = Project(media: [item], tracks: [Track(kind: .audio, clips: [outgoing, incoming])])
        project.transitions = [ClipTransition(from: outgoing.id, to: incoming.id, duration: seconds(0.5))]

        let built = try await CompositionBuilder(project: project, mediaResolver: MediaResolver { _ in url }).build()
        #expect(built.skippedClips.isEmpty)
        #expect(built.audioLayers.count == 2)
        let handles = try #require(built.audioLayers.last)
        #expect(handles.segments.map(\.clipID) == [incoming.id, outgoing.id])
        #expect(handles.segments.first?.timelineRange == CMTimeRange(start: seconds(0.75), end: seconds(1)))
        #expect(handles.segments.last?.timelineRange == CMTimeRange(start: seconds(1), end: seconds(1.25)))

        // Metered for as long as each is heard, not only past the cut.
        _ = try await RenderedAudio.read(built, until: seconds(0.5))
        #expect((built.audioLevels.takePeak(of: outgoing.id)?.left ?? 0) > 0.1)
    }
}
