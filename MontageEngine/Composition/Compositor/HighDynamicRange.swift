import AVFoundation
import CoreImage
import Foundation

extension ProjectColorSpace {
    /// The colour properties of a composition's frames.
    var primaries: String { self == .hlg ? AVVideoColorPrimaries_ITU_R_2020 : AVVideoColorPrimaries_ITU_R_709_2 }
    var transferFunction: String { self == .hlg ? AVVideoTransferFunction_ITU_R_2100_HLG : AVVideoTransferFunction_ITU_R_709_2 }
    var matrix: String { self == .hlg ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2 }

    /// The properties as a video encoder takes them.
    var encodingProperties: [String: String] {
        [
            AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transferFunction, AVVideoYCbCrMatrixKey: matrix,
        ]
    }

    /// The level of SDR white, such as text's or a white page's.
    var whiteLevel: Double { self == .hlg ? 0.75 : 1 }

    /// A picture in standard colours, such as a photo or text, as it is in
    /// this colour space.
    func converted(_ picture: CIImage) -> CIImage {
        guard self == .hlg else { return picture }
        return picture.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": HLGConversion.cubeSize, "inputCubeData": HLGConversion.cube,
        ])
    }

    func converted(_ color: RGBAColor) -> RGBAColor {
        guard self == .hlg else { return color }
        let (red, green, blue) = HLGConversion.levels(red: color.red, green: color.green, blue: color.blue)
        return RGBAColor(red: red, green: green, blue: blue, alpha: color.alpha)
    }
}

/// Standard colours as HLG, matching what VideoToolbox does to SDR video, so
/// photos and text sit at the same levels as the footage around them.
private enum HLGConversion {
    static let cubeSize = 33

    static let cube: Data = {
        var values: [Float] = []
        values.reserveCapacity(cubeSize * cubeSize * cubeSize * 4)
        let top = Double(cubeSize - 1)
        for blue in 0..<cubeSize {
            for green in 0..<cubeSize {
                for red in 0..<cubeSize {
                    let color = levels(red: Double(red) / top, green: Double(green) / top, blue: Double(blue) / top)
                    values += [Float(color.red), Float(color.green), Float(color.blue), 1]
                }
            }
        }
        return values.withUnsafeBytes { Data($0) }
    }()

    static func levels(red: Double, green: Double, blue: Double) -> (red: Double, green: Double, blue: Double) {
        let red = linear(red), green = linear(green), blue = linear(blue)
        // Rec. 709's primaries in Rec. 2020's.
        return (
            encoded(0.6274 * red + 0.3293 * green + 0.0433 * blue),
            encoded(0.0691 * red + 0.9195 * green + 0.0114 * blue),
            encoded(0.0164 * red + 0.0880 * green + 0.8956 * blue)
        )
    }

    /// Rec. 709 as video is graded, close to a plain power.
    private static func linear(_ level: Double) -> Double { pow(min(max(level, 0), 1), 1.961) }

    /// Scene light through HLG's curve, with SDR white at three quarters.
    private static func encoded(_ light: Double) -> Double {
        let light = light * 0.265
        return light <= 1.0 / 12 ? sqrt(3 * light) : 0.17883277 * log(12 * light - 0.28466892) + 0.55991073
    }
}
