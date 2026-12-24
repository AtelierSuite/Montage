import AVFoundation
import ImageIO
import MontageEngine
import UniformTypeIdentifiers

/// Frames as JPEGs small enough to send to an agent.
enum FrameImages {
    /// Nil for a source with no picture.
    @concurrent
    static func frames(of source: RenderSource, at times: [CMTime], fitting side: Int) async throws -> [Data]? {
        guard source.videoComposition != nil else { return nil }
        let generator = AVAssetImageGenerator(asset: source.asset)
        generator.videoComposition = source.videoComposition
        return try await frames(from: generator, at: times, fitting: side)
    }

    @concurrent
    static func frames(ofMediaAt url: URL, kind: MediaItem.Kind, at times: [CMTime], fitting side: Int) async throws -> [Data] {
        if kind == .image {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return [try jpeg(image)]
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        return try await frames(from: generator, at: times, fitting: side)
    }

    private static func frames(from generator: AVAssetImageGenerator, at times: [CMTime], fitting side: Int) async throws -> [Data] {
        generator.maximumSize = CGSize(width: side, height: side)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var images: [Data] = []
        for time in times {
            try Task.checkCancellation()
            images.append(try jpeg(await generator.image(at: time).image))
        }
        return images
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}
