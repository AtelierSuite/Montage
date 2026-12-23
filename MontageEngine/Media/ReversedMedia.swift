@preconcurrency import AVFoundation
import CoreMedia
import VideoToolbox

/// Writes a stretch of a media file backwards, picture and sound.
///
/// Video can only be decoded forwards, so it's read a second or so at a time
/// from the end, each stretch held in memory and written last frame first.
/// Sound is decoded to a temporary file whole, then written from its end.
enum ReversedMedia {
    typealias Failure = DerivedMediaGenerator.Failure

    private static let timescale: CMTimeScale = 90_000
    /// How much memory a stretch of decoded video may take.
    private static let memoryLimit = 256 * 1024 * 1024

    static func make(from source: URL, range: CMTimeRange, to destination: URL) async throws {
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let video = try await asset.loadTracks(withMediaType: .video).first
        let audio = try await DerivedMediaGenerator.mainAudioTrack(of: asset)
        guard video != nil || audio != nil else { throw Failure.noTrack }

        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        var tasks: [@Sendable () async throws -> Void] = []
        if let video {
            let picture = try await Picture(track: video, of: asset, range: range)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: picture.settings)
            input.transform = picture.transform
            let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
            tasks.append { try await picture.write(to: receiver) }
        }
        if let audio {
            let sound = try await Sound(track: audio, of: asset, range: range)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: sound.settings)
            let receiver = writer.inputReceiver(for: input)
            tasks.append { try await sound.write(to: receiver) }
        }
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        do {
            try await withThrowingTaskGroup { group in
                for (index, task) in tasks.enumerated() {
                    group.addTask(executorPreference: DispatchQueue(label: "Montage.Reverse.\(index)")) { try await task() }
                }
                try await group.waitForAll()
            }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
        writer.endSession(atSourceTime: range.duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.failed(writer.error) }
    }

    // MARK: - Picture

    private struct Picture: @unchecked Sendable {
        let track: AVAssetTrack
        let asset: AVAsset
        /// The part of the range asked for that has a picture, and where the
        /// range ends, which backwards is time zero.
        let range: CMTimeRange
        let end: CMTime
        let transform: CGAffineTransform
        let settings: [String: any Sendable]
        private let pixelFormat: OSType
        private let stretch: CMTime

        init(track: AVAssetTrack, of asset: AVAsset, range: CMTimeRange) async throws {
            let (naturalSize, transform, descriptions, rate, dataRate, trackRange, characteristics) = try await track.load(
                .naturalSize, .preferredTransform, .formatDescriptions, .nominalFrameRate, .estimatedDataRate, .timeRange, .mediaCharacteristics
            )
            guard let description = descriptions.first else { throw Failure.noTrack }
            self.track = track
            self.asset = asset
            self.range = range.intersection(trackRange)
            end = range.end
            self.transform = transform
            let isHDR = characteristics.contains(.containsHDRVideo)
            let bits = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int ?? 8
            let isDeep = isHDR || bits > 8
            pixelFormat = isDeep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

            let width = max(Int((abs(naturalSize.width) / 2).rounded()) * 2, 2)
            let height = max(Int((abs(naturalSize.height) / 2).rounded()) * 2, 2)
            let frameRate = rate > 0 ? Double(rate) : 30
            let frameBytes = width * height * (isDeep ? 3 : 2)
            let frames = min(max(ReversedMedia.memoryLimit / max(frameBytes, 1), 4), 60)
            stretch = CMTime(seconds: Double(frames) / frameRate, preferredTimescale: ReversedMedia.timescale)

            // Twice the original's bit rate, or plenty for its size, so
            // encoding it again doesn't show.
            let plenty = Double(width * height) * frameRate * 0.15
            var settings: [String: any Sendable] = [
                AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Int(max(Double(dataRate) * 2, plenty)),
                    AVVideoMaxKeyFrameIntervalKey: max(Int(frameRate.rounded()), 1),
                    AVVideoProfileLevelKey: (isDeep ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String,
                ] as [String: any Sendable],
            ]
            func tag(_ key: CFString) -> String? { CMFormatDescriptionGetExtension(description, extensionKey: key) as? String }
            if let primaries = tag(kCMFormatDescriptionExtension_ColorPrimaries),
               let transferFunction = tag(kCMFormatDescriptionExtension_TransferFunction),
               let matrix = tag(kCMFormatDescriptionExtension_YCbCrMatrix) {
                settings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transferFunction, AVVideoYCbCrMatrixKey: matrix,
                ]
            }
            self.settings = settings
        }

        func write(to receiver: AVAssetWriterInput.PixelBufferReceiver) async throws {
            defer { receiver.finish() }
            var before = range.end
            while before > range.start {
                try Task.checkCancellation()
                let start = max(before - stretch, range.start)
                let frames = try self.frames(in: CMTimeRange(start: start, end: before))
                for frame in frames.reversed() {
                    nonisolated(unsafe) let buffer = frame.buffer
                    try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer), with: end - frame.end)
                }
                before = start
            }
        }

        /// The frames shown in a stretch, with when each stops showing.
        private func frames(in stretch: CMTimeRange) throws -> [(buffer: CVPixelBuffer, end: CMTime)] {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = stretch
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable](),
            ])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            guard reader.startReading() else { throw Failure.failed(reader.error) }
            var shown: [(buffer: CVPixelBuffer, start: CMTime)] = []
            while let sample = output.copyNextSampleBuffer() {
                guard let buffer = sample.imageBuffer else { continue }
                let start = max(sample.presentationTimeStamp, stretch.start)
                guard start < stretch.end else { continue }
                if shown.last?.start == start { shown.removeLast() }
                shown.append((buffer, start))
            }
            if reader.status == .failed { throw Failure.failed(reader.error) }
            return shown.indices.map { index in
                (shown[index].buffer, index + 1 < shown.count ? shown[index + 1].start : stretch.end)
            }
        }
    }

    // MARK: - Sound

    private struct Sound: @unchecked Sendable {
        let track: AVAssetTrack
        let asset: AVAsset
        let range: CMTimeRange
        let settings: [String: any Sendable]
        private let sampleRate: Double
        private static let channels = 2
        private static let bytesPerFrame = channels * MemoryLayout<Float32>.size

        init(track: AVAssetTrack, of asset: AVAsset, range: CMTimeRange) async throws {
            let descriptions = try await track.load(.formatDescriptions)
            self.track = track
            self.asset = asset
            self.range = range
            sampleRate = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate } ?? 48_000
            settings = [
                AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: Self.channels,
                AVChannelLayoutKey: DerivedMediaGenerator.stereoLayout, AVEncoderBitDepthHintKey: 24,
            ]
        }

        func write(to receiver: AVAssetWriterInput.SampleBufferReceiver) async throws {
            defer { receiver.finish() }
            let url = FileManager.default.temporaryDirectory.appending(path: "Montage Reverse \(UUID().uuidString).pcm")
            defer { try? FileManager.default.removeItem(at: url) }
            let count = try decode(to: url)
            guard count > 0 else { return }
            let samples = try Data(contentsOf: url, options: .alwaysMapped)

            var format: CMAudioFormatDescription?
            var description = AudioStreamBasicDescription(
                mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(Self.bytesPerFrame),
                mFramesPerPacket: 1, mBytesPerFrame: UInt32(Self.bytesPerFrame), mChannelsPerFrame: UInt32(Self.channels),
                mBitsPerChannel: 32, mReserved: 0
            )
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &format
            )
            guard let format else { throw Failure.failed(nil) }
            let piece = 16_384
            var written = 0
            while written < count {
                try Task.checkCancellation()
                let length = min(piece, count - written)
                nonisolated(unsafe) let buffer = try self.buffer(of: samples, count: count, from: written, length: length, format: format)
                try await receiver.append(CMReadySampleBuffer(unsafeBuffer: buffer))
                written += length
            }
        }

        /// Decodes the range as stereo samples into a file, each where it
        /// plays, so sound that starts late has silence before it. Returns
        /// how many there are.
        private func decode(to url: URL) throws -> Int {
            let count = Int((range.duration.seconds * sampleRate).rounded())
            guard count > 0, FileManager.default.createFile(atPath: url.path, contents: nil) else { return 0 }
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: UInt64(count * Self.bytesPerFrame))

            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = range
            let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: Self.channels,
                AVChannelLayoutKey: DerivedMediaGenerator.stereoLayout, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
            reader.add(output)
            guard reader.startReading() else { throw Failure.failed(reader.error) }
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let data = try sample.dataBuffer?.dataBytes() else { continue }
                let first = Int(((sample.presentationTimeStamp - range.start).seconds * sampleRate).rounded())
                let skipped = max(-first, 0), length = min(data.count / Self.bytesPerFrame, count - first) - skipped
                guard length > 0 else { continue }
                try file.seek(toOffset: UInt64((first + skipped) * Self.bytesPerFrame))
                try file.write(contentsOf: data.dropFirst(skipped * Self.bytesPerFrame).prefix(length * Self.bytesPerFrame))
            }
            if reader.status == .failed { throw Failure.failed(reader.error) }
            return count
        }

        private func buffer(of samples: Data, count: Int, from written: Int, length: Int, format: CMAudioFormatDescription) throws -> CMSampleBuffer {
            var reversed = [Float32](repeating: 0, count: length * Self.channels)
            samples.withUnsafeBytes { raw in
                let source = raw.bindMemory(to: Float32.self)
                for frame in 0..<length {
                    let from = (count - 1 - written - frame) * Self.channels
                    for channel in 0..<Self.channels { reversed[frame * Self.channels + channel] = source[from + channel] }
                }
            }
            let bytes = length * Self.bytesPerFrame
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
            )
            guard let block else { throw Failure.failed(nil) }
            CMBlockBufferReplaceDataBytes(with: reversed, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
            var buffer: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: length,
                presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(sampleRate)),
                packetDescriptions: nil, sampleBufferOut: &buffer
            )
            guard let buffer else { throw Failure.failed(nil) }
            return buffer
        }
    }
}
