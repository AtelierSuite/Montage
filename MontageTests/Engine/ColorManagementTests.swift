@preconcurrency import AVFoundation
import CoreImage
import CoreMedia
import Foundation
@testable import MontageEngine
import Testing
import VideoToolbox

/// Video in five grey bars, at a colour space's levels, and projects that
/// show it, read back as they're drawn and as they're exported.
struct ColorManagementTests {
    private static let levels = [0.0, 0.25, 0.5, 0.75, 1.0]
    private static let size = CGSize(width: 320, height: 180)
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ColorManagementTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func bars(in colorSpace: ProjectColorSpace) async throws -> URL {
        let url = folder.appending(path: "\(colorSpace.rawValue).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
            AVVideoColorPropertiesKey: colorSpace.encodingProperties,
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String],
        ])
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, [
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
        ] as CFDictionary, &made)
        nonisolated(unsafe) let buffer = try #require(made)
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, colorSpace.primaries), (kCVImageBufferTransferFunctionKey, colorSpace.transferFunction),
            (kCVImageBufferYCbCrMatrixKey, colorSpace.matrix),
        ] { CVBufferSetAttachment(buffer, key, value as CFString, .shouldPropagate) }
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            for row in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                let pixels = (base + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)).assumingMemoryBound(to: UInt16.self)
                for column in 0..<320 {
                    let level = plane == 0 ? 64 + 876 * Self.levels[column * 5 / 320] : 512
                    pixels[column] = UInt16(level.rounded()) << 6
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for frame in 0..<30 {
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer), with: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        receiver.finish()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    private func builder(showing url: URL?, in colorSpace: ProjectColorSpace, layer: ClipContent? = nil) -> CompositionBuilder {
        let second = CMTimeRange(start: .zero, duration: CMTime(value: 30, timescale: 30))
        var project = Project(settings: ProjectSettings(renderSize: Self.size, colorSpace: colorSpace))
        if let url {
            let item = MediaItem(
                name: "Bars", kind: .video, location: .package(path: "bars.mov"),
                metadata: MediaMetadata(duration: second.duration, naturalSize: Self.size, nominalFrameRate: 30)
            )
            project.media = [item]
            project.tracks = [Track(kind: .video, clips: [Clip(mediaID: item.id, sourceRange: second)])]
            return CompositionBuilder(project: project, mediaResolver: MediaResolver { _ in url })
        }
        if let layer { project.tracks = [Track(kind: .video, clips: [Clip(content: layer, sourceRange: second)])] }
        return CompositionBuilder(project: project, mediaResolver: MediaResolver { _ in nil })
    }

    /// The luma, from 0 to 1, in the middle of each of the frame's bars.
    private func luma(of asset: AVAsset, through composition: AVVideoComposition?) async throws -> [Double] {
        let reader = try AVAssetReader(asset: asset)
        let settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange]
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let output: AVAssetReaderOutput
        if let composition {
            let drawn = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: settings)
            drawn.videoComposition = composition
            output = drawn
        } else {
            output = AVAssetReaderTrackOutput(track: try #require(tracks.first), outputSettings: settings)
        }
        reader.add(output)
        #expect(reader.startReading())
        let frame = try #require(output.copyNextSampleBuffer()?.imageBuffer)
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(frame, 0))
        let row = (base + 90 * CVPixelBufferGetBytesPerRowOfPlane(frame, 0)).assumingMemoryBound(to: UInt16.self)
        return Self.levels.indices.map { (Double(row[$0 * 64 + 32] >> 6) - 64) / 876 }
    }

    private func drawn(_ builder: CompositionBuilder) async throws -> [Double] {
        let built = try await builder.build()
        return try await luma(of: built.composition, through: built.videoComposition)
    }

    private func expect(_ levels: [Double], near expected: [Double], within tolerance: Double = 0.015) {
        for (level, expected) in zip(levels, expected) { #expect(abs(level - expected) < tolerance, "\(levels)") }
    }

    @Test func standardVideoKeepsItsLevels() async throws {
        expect(try await drawn(builder(showing: bars(in: .rec709), in: .rec709)), near: Self.levels)
    }

    @Test func hdrVideoKeepsItsLevelsInAnHDRProject() async throws {
        expect(try await drawn(builder(showing: bars(in: .hlg), in: .hlg)), near: Self.levels)
    }

    @Test func hdrVideoIsToneMappedInAStandardProject() async throws {
        let levels = try await drawn(builder(showing: bars(in: .hlg), in: .rec709))
        #expect(levels[0] < 0.02 && levels[4] > 0.95)
        // The middle bars would be at their HLG levels if they weren't converted.
        #expect(levels[2] < 0.45 && levels[3] < 0.7)
        #expect(levels == levels.sorted())
    }

    @Test func standardWhiteSitsAtThreeQuartersInAnHDRProject() async throws {
        let video = try await drawn(builder(showing: bars(in: .rec709), in: .hlg))
        #expect(abs(video[4] - 0.75) < 0.015)
        // Shapes, text and photos are put at the levels video is.
        for (index, level) in Self.levels.enumerated() {
            let shape = ShapeContent(.rectangle, size: CGSize(width: 1920, height: 1080), fill: LayerFill(color: RGBAColor(white: level)))
            let levels = try await drawn(builder(showing: nil, in: .hlg, layer: .shape(shape)))
            #expect(abs(levels[2] - video[index]) < 0.02, "\(level): \(levels[2]), video \(video[index])")
        }
    }

    @Test func convertsSeeThroughColoursAsSolidOnes() throws {
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        let grey = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25, alpha: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        var pixel = [Float](repeating: 0, count: 4)
        context.render(
            ProjectColorSpace.hlg.converted(grey), toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 1, y: 1, width: 1, height: 1),
            format: .RGBAf, colorSpace: nil
        )
        let solid = ProjectColorSpace.hlg.converted(RGBAColor(white: 0.25)).red
        #expect(abs(Double(pixel[3]) - 0.5) < 0.01)
        #expect(abs(Double(pixel[0]) / 0.5 - solid) < 0.02, "\(pixel)")
    }

    private func export(_ builder: CompositionBuilder, codec: ExportVideoCodec) async throws -> (levels: [Double], format: CMFormatDescription) {
        let url = folder.appending(path: "Export \(codec.rawValue).mp4")
        let source = RenderSource(try await builder.build())
        try await MP4Export(source: source, settings: ExportSettings(codec: codec, quality: .maximum), url: url) { _ in }.run()
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        return (try await luma(of: asset, through: nil), try #require(try await track.load(.formatDescriptions).first))
    }

    private func value(_ key: CFString, of format: CMFormatDescription) -> String? {
        CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
    }

    @Test func exportsAnHDRProjectInTenBitsTaggedAsHLG() async throws {
        let exported = try await export(builder(showing: bars(in: .hlg), in: .hlg), codec: .hevc)
        expect(exported.levels, near: Self.levels, within: 0.025)
        #expect(value(kCMFormatDescriptionExtension_TransferFunction, of: exported.format) == AVVideoTransferFunction_ITU_R_2100_HLG)
        #expect(value(kCMFormatDescriptionExtension_ColorPrimaries, of: exported.format) == AVVideoColorPrimaries_ITU_R_2020)
        #expect(CMFormatDescriptionGetExtension(exported.format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int == 10)
    }

    @Test(arguments: [ExportVideoCodec.h264, .hevc])
    func exportsAStandardProjectTaggedAsRec709(codec: ExportVideoCodec) async throws {
        let exported = try await export(builder(showing: bars(in: .rec709), in: .rec709), codec: codec)
        expect(exported.levels, near: Self.levels, within: 0.025)
        #expect(value(kCMFormatDescriptionExtension_TransferFunction, of: exported.format) == AVVideoTransferFunction_ITU_R_709_2)
        #expect(value(kCMFormatDescriptionExtension_ColorPrimaries, of: exported.format) == AVVideoColorPrimaries_ITU_R_709_2)
    }

    @Test func tellsHDRVideoFromStandard() async throws {
        let hdr = try await MediaProbe.probe(bars(in: .hlg)).metadata
        let standard = try await MediaProbe.probe(bars(in: .rec709)).metadata
        #expect(hdr.isHDR && !standard.isHDR)
        func settings(_ metadata: MediaMetadata) -> ProjectSettings? {
            ProjectSettings(matching: MediaItem(name: "Bars", kind: .video, location: .package(path: "bars.mov"), metadata: metadata))
        }
        #expect(settings(hdr)?.colorSpace == .hlg)
        #expect(settings(standard)?.colorSpace == .rec709)
    }

    @Test func proxiesOfHDRVideoStayHDR() async throws {
        let proxy = folder.appending(path: "Proxy.mov")
        try await DerivedMediaGenerator.makeProxy(from: bars(in: .hlg), to: proxy)
        expect(try await drawn(builder(showing: proxy, in: .hlg)), near: Self.levels, within: 0.025)
    }

    @Test func keepsTheColourSpaceInTheFile() throws {
        let hdr = ProjectSettings(colorSpace: .hlg)
        #expect(try JSONDecoder().decode(ProjectSettings.self, from: JSONEncoder().encode(hdr)) == hdr)
        // Projects in Rec. 709 are written as they were before there was a choice.
        #expect(!String(decoding: try JSONEncoder().encode(ProjectSettings()), as: UTF8.self).contains("colorSpace"))
    }
}
