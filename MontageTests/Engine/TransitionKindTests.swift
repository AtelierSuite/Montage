import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

struct TransitionKindTests {
    private static let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
    private let red = CIImage(color: .red).cropped(to: frame)
    private let blue = CIImage(color: .blue).cropped(to: frame)

    /// The colour a quarter of the frame in from an edge, y down.
    private func color(_ kind: ClipTransition.Kind, _ direction: ClipTransition.Direction = .left, _ progress: Double, x: CGFloat, y: CGFloat) -> [UInt8] {
        let mixed = FrameComposer.mix(from: red, to: blue, kind: kind, direction: direction, progress: progress, in: Self.frame)
        var pixel = [UInt8](repeating: 0, count: 4)
        Self.context.render(mixed, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: 99 - y, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return pixel
    }

    private let redPixel: [UInt8] = [255, 0, 0, 255]
    private let bluePixel: [UInt8] = [0, 0, 255, 255]

    @Test(arguments: [ClipTransition.Kind.wipe, .push, .slide])
    func movesInTheDirectionItSays(kind: ClipTransition.Kind) {
        // Two fifths through, the incoming picture has the side it comes from.
        #expect(color(kind, .left, 0.4, x: 80, y: 50) == bluePixel)
        #expect(color(kind, .left, 0.4, x: 20, y: 50) == redPixel)
        #expect(color(kind, .right, 0.4, x: 20, y: 50) == bluePixel)
        #expect(color(kind, .right, 0.4, x: 80, y: 50) == redPixel)
        #expect(color(kind, .up, 0.4, x: 50, y: 80) == bluePixel)
        #expect(color(kind, .up, 0.4, x: 50, y: 20) == redPixel)
        #expect(color(kind, .down, 0.4, x: 50, y: 20) == bluePixel)
        #expect(color(kind, .down, 0.4, x: 50, y: 80) == redPixel)
    }

    @Test func pushMovesTheOutgoingPictureAndSlideLeavesIt() {
        // Red on the left half, green on the right.
        let outgoing = CIImage(color: .green).cropped(to: CGRect(x: 50, y: 0, width: 50, height: 100)).composited(over: red)
        func pixel(_ kind: ClipTransition.Kind) -> [UInt8] {
            let mixed = FrameComposer.mix(from: outgoing, to: blue, kind: kind, direction: .left, progress: 0.4, in: Self.frame)
            var pixel = [UInt8](repeating: 0, count: 4)
            Self.context.render(mixed, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 30, y: 50, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return pixel
        }
        #expect(pixel(.push) == [0, 255, 0, 255])
        #expect(pixel(.slide) == redPixel)
    }

    @Test(arguments: [(ClipTransition.Kind.fadeThroughBlack, UInt8(0)), (.fadeThroughWhite, UInt8(255))])
    func fadesThroughAColour(kind: ClipTransition.Kind, level: UInt8) {
        #expect(color(kind, .left, 0, x: 50, y: 50) == redPixel)
        #expect(color(kind, .left, 0.5, x: 50, y: 50) == [level, level, level, 255])
        #expect(color(kind, .left, 1, x: 50, y: 50) == bluePixel)
        let early = color(kind, .left, 0.25, x: 50, y: 50)
        #expect(abs(Int(early[1]) - Int(level) / 2) <= 1 && early[3] == 255)
    }

    @Test func savesItsKindAndDirection() throws {
        let transition = ClipTransition(kind: .push, from: UUID(), to: UUID(), beforeCut: .zero, afterCut: CMTime(value: 1, timescale: 2), direction: .up)
        #expect(try JSONDecoder().decode(ClipTransition.self, from: JSONEncoder().encode(transition)) == transition)
    }
}
