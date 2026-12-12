import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

struct ClipCropTests {
    private let renderSize = CGSize(width: 160, height: 90)

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }

    @Test func theVisibleRectIsWhatTheEdgesLeave() {
        let crop = ClipCrop(left: 0.1, right: 0.2, top: 0.3, bottom: 0.1)
        let rect = crop.visibleRect(at: .zero)
        #expect(abs(rect.minX - 0.1) < 1e-9)
        #expect(abs(rect.maxX - 0.8) < 1e-9)
        #expect(abs(rect.minY - 0.3) < 1e-9)
        #expect(abs(rect.maxY - 0.9) < 1e-9)
    }

    @Test func edgesCutPastEachOtherLeaveNothing() {
        let rect = ClipCrop(left: 0.7, right: 0.6, top: -1, bottom: 2).visibleRect(at: .zero)
        #expect(rect.width == 0)
        #expect(rect.height == 0)
    }

    @Test func anEmptyCropIsLeftOutOfTheProjectFile() throws {
        let clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(2)))
        let json = String(decoding: try JSONEncoder().encode(clip), as: UTF8.self)
        #expect(!json.contains("\"crop\""))
        #expect(try JSONDecoder().decode(Clip.self, from: Data(json.utf8)).crop.isEmpty)
    }

    @Test func aKeyframedCropRoundTrips() throws {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(2)))
        clip.crop = ClipCrop(right: 0.37, softness: 0.05)
        clip.crop.left = Animatable(0, keyframes: [Keyframe(time: .zero, value: 0), Keyframe(time: time(1), value: 0.5)])
        let decoded = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(decoded == clip)
        #expect(abs(decoded.crop.left.value(at: time(0.5)) - 0.25) < 1e-9)
    }

    @Test func cropKeyframesAreClipKeyframes() {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(4)))
        clip.crop.top = Animatable(0, keyframes: [Keyframe(time: time(1), value: 0), Keyframe(time: time(3), value: 0.5)])
        #expect(clip.keyframeTimes == [time(1), time(3)])
        clip.removeKeyframes(at: time(1))
        #expect(clip.crop.top.keyframes.map(\.time) == [time(3)])
    }

    @Test func trimmingTheStartKeepsCropKeyframesOnTheirFrames() {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(4)))
        clip.crop.bottom = Animatable(0, keyframes: [Keyframe(time: time(2), value: 0.4)])
        clip.shiftKeyframes(by: .zero - time(1))
        #expect(clip.crop.bottom.keyframes.map(\.time) == [time(1)])
    }

    @Test func theCanvasOutlinesOnlyWhatsLeft() {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(2)))
        clip.crop = ClipCrop(left: 0.25, top: 0.5)
        let layer = LayerPlacement(clip: clip, pictureSize: renderSize, renderSize: renderSize, at: .zero)
        #expect(layer.corners.first == CGPoint(x: 40, y: 45))
        #expect(layer.corners[2] == CGPoint(x: 160, y: 90))
        #expect(!layer.contains(CGPoint(x: 20, y: 60)))
        #expect(!layer.contains(CGPoint(x: 80, y: 20)))
        #expect(layer.contains(CGPoint(x: 80, y: 60)))
    }

    @Test func theCropMovesWithTheClip() {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(2)))
        clip.crop = ClipCrop(left: 0.5)
        clip.transform.position = Animatable(CGPoint(x: 0.25, y: 0.5))
        let layer = LayerPlacement(clip: clip, pictureSize: renderSize, renderSize: renderSize, at: .zero)
        // The picture's right half, moved a quarter of the frame left.
        #expect(layer.corners.first == CGPoint(x: 40, y: 0))
        #expect(layer.corners[1] == CGPoint(x: 120, y: 0))
    }

    @Test func theCompositorCutsAwayTheCroppedEdges() throws {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(2)))
        clip.crop = ClipCrop(left: 0.25, top: 0.5)
        let pixels = try render(clip)
        #expect(pixels.alpha(x: 20, y: 70) == 0)
        #expect(pixels.alpha(x: 100, y: 20) == 0)
        #expect(pixels.alpha(x: 100, y: 70) == 255)
    }

    @Test func aSoftCropFadesInsideTheEdge() throws {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(2)))
        clip.crop = ClipCrop(left: 0.25, softness: 0.1)
        let pixels = try render(clip)
        #expect(pixels.alpha(x: 30, y: 45) == 0)
        let edge = pixels.alpha(x: 42, y: 45)
        #expect(edge > 0 && edge < 255)
        #expect(pixels.alpha(x: 120, y: 45) == 255)
    }

    @Test func cropKeyframesAreFollowed() throws {
        var clip = Clip(mediaID: UUID(), sourceRange: CMTimeRange(start: .zero, duration: time(2)))
        clip.crop.right = Animatable(0, keyframes: [Keyframe(time: .zero, value: 0), Keyframe(time: time(1), value: 0.5)])
        #expect(try render(clip, at: .zero).alpha(x: 150, y: 45) == 255)
        #expect(try render(clip, at: time(1)).alpha(x: 150, y: 45) == 0)
        #expect(try render(clip, at: time(1)).alpha(x: 60, y: 45) == 255)
    }

    /// A white picture filling the frame, drawn with the clip's crop, as
    /// alpha values with y running down.
    private func render(_ clip: Clip, at clipTime: CMTime = .zero) throws -> AlphaPixels {
        let layer = FrameComposer.Layer(
            image: CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: renderSize)),
            layer: CompositorLayer(source: .drawn, clip: clip, naturalSize: renderSize, preferredTransform: .identity),
            clip: clip
        )
        let picture = FrameComposer.picture(layer, at: clipTime, renderSize: renderSize, outputSize: renderSize)
        return try #require(AlphaPixels(picture, size: renderSize))
    }
}

private struct AlphaPixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(_ image: CIImage, size: CGSize) {
        width = Int(size.width)
        height = Int(size.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        context.render(
            image, toBitmap: &bytes, rowBytes: width * 4, bounds: CGRect(origin: .zero, size: size), format: .RGBA8,
            colorSpace: nil
        )
        self.bytes = bytes
    }

    func alpha(x: Int, y: Int) -> UInt8 {
        bytes[(y * width + x) * 4 + 3]
    }
}
