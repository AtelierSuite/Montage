@preconcurrency import AVFoundation
import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

/// Keeps copies of media in a folder of its own.
struct FolderStore: DerivedMediaStore {
    let folder: URL

    func url(for item: MediaItem, _ kind: DerivedMedia) -> URL? { folder.appending(path: kind.fileName(for: item)) }
}

private func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }

/// Clips played backwards, held on a frame, and at a changing speed.
struct RetimingModelTests {
    private let item = MediaItem(
        name: "Movie.mov", kind: .video, location: .package(path: "Movie.mov"),
        metadata: MediaMetadata(duration: seconds(10), naturalSize: CGSize(width: 160, height: 90), nominalFrameRate: 30, audioChannelCount: 1)
    )

    private func project(_ change: (inout Clip) -> Void = { _ in }) -> (project: Project, id: Clip.ID) {
        var clip = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(4)))
        change(&clip)
        return (Project(media: [item], tracks: [Track(kind: .video, clips: [clip])]), clip.id)
    }

    @Test func trimmingAReversedClipTakesFromTheOtherEndOfItsMedia() throws {
        var (project, id) = project { $0.isReversed = true }
        project.trimClip(id, edge: .start, to: seconds(1))
        var clip = try #require(project.clip(id: id)?.clip)
        #expect(clip.sourceRange == CMTimeRange(start: seconds(2), duration: seconds(3)))
        #expect(clip.sourceTime(seconds(1)) == seconds(5))
        // Its end can grow only as far as its media has before what it plays.
        project.trimClip(id, edge: .end, to: seconds(9))
        clip = try #require(project.clip(id: id)?.clip)
        #expect(clip.sourceRange == CMTimeRange(start: .zero, duration: seconds(5)))
        #expect(clip.timelineRange.end == seconds(6))
    }

    @Test func splittingKeepsEveryFrameWhereItWas() throws {
        for change in [
            { $0.isReversed = true }, { $0.speedCurve = SpeedCurve.Preset.slowMiddle.curve },
            { $0.speedCurve = SpeedCurve.Preset.speedUp.curve; $0.isReversed = true },
        ] as [(inout Clip) -> Void] {
            var (project, id) = project(change)
            let whole = try #require(project.clip(id: id)?.clip)
            let cut = project.splitClip(id, at: seconds(1.5))
            let after = try #require(cut)
            let parts = [id, after].compactMap { project.clip(id: $0)?.clip }
            #expect(parts[0].timelineRange.end == seconds(1.5) && parts[1].timelineRange == CMTimeRange(start: seconds(1.5), end: seconds(4)))
            for time in stride(from: 0.0, to: 3.95, by: 0.25) {
                let part = time < 1.5 ? parts[0] : parts[1]
                let difference = part.sourceTime(seconds(time)).seconds - whole.sourceTime(seconds(time)).seconds
                #expect(abs(difference) < 0.01, "\(time): \(difference)")
            }
        }
    }

    @Test func aCurveKeepsTheClipsLength() {
        for preset in SpeedCurve.Preset.allCases {
            let curve = preset.curve
            #expect(curve.preset == preset)
            #expect(curve.mediaFraction(at: 0) == 0 && curve.mediaFraction(at: 1) == 1)
            let steps = stride(from: 0.0, through: 1, by: 0.05).map(curve.mediaFraction)
            #expect(steps == steps.sorted())
        }
        #expect(SpeedCurve.Preset.speedUp.curve.mediaFraction(at: 0.5) < 0.4)
        #expect(SpeedCurve.Preset.slowDown.curve.mediaFraction(at: 0.5) > 0.6)
    }

    @Test func aFreezeFrameMakesRoomForItself() throws {
        var (project, id) = project()
        project.markers = [Marker(time: seconds(3))]
        let added = project.addFreezeFrame(ofClip: id, at: seconds(1), lasting: seconds(2), syncingTracks: true)
        let still = try #require(added)
        let clips = project.tracks[0].clips
        #expect(clips.map(\.timelineRange) == [
            CMTimeRange(start: .zero, end: seconds(1)), CMTimeRange(start: seconds(1), end: seconds(3)),
            CMTimeRange(start: seconds(3), end: seconds(6)),
        ])
        #expect(clips[1].id == still && clips[1].freezeTime == seconds(3) && clips[1].isAudioDetached)
        #expect(clips[2].sourceRange.start == seconds(3))
        #expect(project.markers.map(\.time) == [seconds(5)])
        // It can be any length, like a photo, and has no speed to change.
        project.removeClips([clips[2].id])
        project.trimClip(still, edge: .end, to: seconds(60))
        #expect(project.clip(id: still)?.clip.timelineRange.end == seconds(60))
        #expect(!project.canChangeSpeed(of: still) && !project.canDetachAudio(from: still))
    }

    @Test func aFreezeFrameKeepsLinkedSoundInStep() throws {
        var (project, id) = project()
        let sound = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(4)))
        project.tracks.append(Track(kind: .audio, clips: [sound]))
        project.linkClips([id, sound.id])
        project.addFreezeFrame(ofClip: id, at: seconds(1), lasting: seconds(2))
        #expect(project.tracks[1].clips.map(\.timelineStart) == [.zero, seconds(3)])
        #expect(project.tracks[0].clips.map(\.timelineStart) == [.zero, seconds(1), seconds(3)])
    }

    @Test func aFreezeFrameOfAReversedClipHoldsTheFrameShown() throws {
        var (project, id) = project { $0.isReversed = true }
        let added = project.addFreezeFrame(ofClip: id, at: .zero, lasting: seconds(2))
        let still = try #require(added.flatMap { project.clip(id: $0)?.clip })
        let time = try #require(still.freezeTime)
        #expect(time < seconds(6) && time > seconds(5.97))
    }

    @Test func aFreezeFrameKeepsTheLookOfItsMoment() throws {
        var (project, id) = project {
            $0.opacity = Animatable(1, keyframes: [Keyframe(time: .zero, value: 0), Keyframe(time: seconds(2), value: 1)])
        }
        let added = project.addFreezeFrame(ofClip: id, at: seconds(1), lasting: seconds(2))
        let still = try #require(added)
        #expect(project.clip(id: still)?.clip.opacity == Animatable(0.5))
    }

    @Test func readsWhatItWrites() throws {
        var clip = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(4)))
        #expect(!String(decoding: try JSONEncoder().encode(clip), as: UTF8.self).contains("isReversed"))
        clip.isReversed = true
        clip.speedCurve = SpeedCurve.Preset.fastMiddle.curve
        clip.freezeTime = seconds(3)
        #expect(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip)) == clip)
    }

    @Test func reversedCopiesCoverWhatPlaysAndABitMore() {
        let (project, _) = project { $0.isReversed = true }
        #expect(DerivedMedia.reversedCopies(neededIn: project) == [item.id: .reversed(CMTimeRange(start: .zero, end: seconds(10)))])
        #expect(DerivedMedia.reversedCopies(neededIn: self.project().project).isEmpty)
    }
}

/// The same, as they're drawn and heard, from a movie that gets brighter
/// frame by frame, with a tone at its start.
struct RetimingRenderTests {
    private let folder: URL
    private let store: FolderStore
    private let movie: URL
    private let item: MediaItem
    private static let frameCount = 60

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "RetimingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = FolderStore(folder: folder)
        movie = folder.appending(path: "Movie.mov")
        try await Self.write(to: movie)
        item = MediaItem(name: "Movie.mov", kind: .video, location: .package(path: "Movie.mov"), metadata: try await MediaProbe.probe(movie).metadata)
    }

    private static func write(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90,
            AVVideoColorPropertiesKey: ProjectColorSpace.rec709.encodingProperties,
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        let frames = writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: nil)
        let samples = writer.inputReceiver(for: audio)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        async let picture: Void = {
            for frame in 0..<frameCount {
                var made: CVPixelBuffer?
                CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA, [
                    kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
                ] as CFDictionary, &made)
                nonisolated(unsafe) let buffer = made!
                CVPixelBufferLockBaseAddress(buffer, [])
                memset(CVPixelBufferGetBaseAddress(buffer)!, Int32(frame * 4), CVPixelBufferGetDataSize(buffer))
                CVPixelBufferUnlockBaseAddress(buffer, [])
                try await frames.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer), with: CMTime(value: CMTimeValue(frame), timescale: 30))
            }
            frames.finish()
        }()
        async let sound: Void = {
            let tone = (0..<96_000).map { $0 < 24_000 ? Int16(16_000 * sin(Double($0) * 2 * .pi * 440 / 48_000)) : 0 }
            nonisolated(unsafe) let buffer = try sampleBuffer(tone)
            try await samples.append(CMReadySampleBuffer(unsafeBuffer: buffer))
            samples.finish()
        }()
        _ = try await (picture, sound)
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    private static func sampleBuffer(_ samples: [Int16]) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &format
        )
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: samples.count * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: samples.count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        let data = try #require(block)
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: data, offsetIntoDestination: 0, dataLength: samples.count * 2)
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: data, formatDescription: try #require(format), sampleCount: samples.count,
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &buffer
        )
        return try #require(buffer)
    }

    private func project(from start: Double = 0, lasting length: Double = 2, _ change: (inout Clip) -> Void) -> Project {
        var clip = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(start), duration: seconds(length)))
        change(&clip)
        return Project(
            settings: ProjectSettings(renderSize: CGSize(width: 160, height: 90)), media: [item], tracks: [Track(kind: .video, clips: [clip])]
        )
    }

    private func build(_ project: Project, reversing: Bool = true) async throws -> BuiltComposition {
        let resolver = MediaResolver { [movie] _ in movie }
        if reversing { #expect(await DerivedMediaCache(store: store).makeReversedCopies(neededIn: project, resolver: resolver)) }
        return try await CompositionBuilder(project: project, mediaResolver: resolver.findingDerivedMedia(in: store)).build()
    }

    /// Which frame of the movie each frame drawn shows.
    private func shown(_ built: BuiltComposition) async throws -> [Double] {
        let reader = try AVAssetReader(asset: built.composition)
        let tracks = try await built.composition.loadTracks(withMediaType: .video)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.videoComposition = built.videoComposition
        reader.add(output)
        #expect(reader.startReading())
        var frames: [Double] = []
        while let buffer = output.copyNextSampleBuffer()?.imageBuffer {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            let row = CVPixelBufferGetBaseAddress(buffer)! + 45 * CVPixelBufferGetBytesPerRow(buffer) + 80 * 4
            frames.append(Double(row.load(as: UInt8.self)) / 4)
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        return frames
    }

    /// How loud each tenth of a second is.
    private func loudness(_ built: BuiltComposition) async throws -> [Double] {
        let reader = try AVAssetReader(asset: built.composition)
        let tracks = try await built.composition.loadTracks(withMediaType: .audio)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        #expect(reader.startReading())
        var samples: [Float32] = []
        while let data = try output.copyNextSampleBuffer()?.dataBuffer?.dataBytes() {
            data.withUnsafeBytes { samples += Array($0.bindMemory(to: Float32.self)) }
        }
        return stride(from: 0, to: samples.count, by: 4800).map { start in
            Double(samples[start..<min(start + 4800, samples.count)].map(abs).max() ?? 0)
        }
    }

    @Test func playsBackwards() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let built = try await build(project { $0.isReversed = true })
        let frames = try await shown(built)
        #expect(frames.count == 60)
        for (index, frame) in frames.enumerated() { #expect(abs(frame - Double(59 - index)) < 1.5, "\(index): \(frame)") }
        // The tone the movie starts with is at the end.
        let loudness = try await loudness(built)
        #expect(loudness.prefix(14).allSatisfy { $0 < 0.02 }, "\(loudness)")
        #expect(loudness[16...18].allSatisfy { $0 > 0.2 }, "\(loudness)")
    }

    @Test func playsPartOfTheMediaBackwardsAtAnotherSpeed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = try await shown(build(project(from: 0.5, lasting: 1) {
            $0.isReversed = true
            $0.speed = ClipSpeed(media: 1, timeline: 2)!
        }))
        #expect(frames.count == 60)
        #expect(abs(frames[0] - 44) < 1.5 && abs(frames[30] - 29.5) < 1.5 && abs(frames[59] - 15) < 1.5, "\(frames)")
    }

    @Test func holdsItsFirstFrameUntilItsCopyIsMade() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = try await shown(build(project { $0.isReversed = true }, reversing: false))
        #expect(frames.count == 60 && frames.allSatisfy { abs($0 - 59) < 1.5 }, "\(frames)")
    }

    @Test func holdsAFreezeFrame() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var project = project { _ in }
        project.addFreezeFrame(ofClip: project.tracks[0].clips[0].id, at: seconds(1), lasting: seconds(3))
        let frames = try await shown(build(project))
        #expect(frames.count == 150)
        #expect(abs(frames[15] - 15) < 1.5 && abs(frames[135] - 45) < 1.5)
        #expect(frames[30..<120].allSatisfy { abs($0 - 30) < 1.5 }, "\(frames)")
    }

    @Test func followsASpeedCurve() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let curve = SpeedCurve.Preset.speedUp.curve
        let frames = try await shown(build(project { $0.speedCurve = curve }))
        #expect(frames.count == 60)
        for (index, frame) in frames.enumerated() {
            #expect(abs(frame - curve.mediaFraction(at: Double(index) / 60) * 60) < 2.5, "\(index): \(frame)")
        }
    }
}
