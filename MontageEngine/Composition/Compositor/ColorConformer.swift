import CoreVideo
import VideoToolbox

/// Converts video frames to the project's colours, tone-mapping HDR where
/// they're Rec. 709. AVFoundation can do it on the way into the compositor,
/// but hands over each track's first frame unconverted.
///
/// Used on the compositor's queue only.
final class ColorConformer {
    private struct Shape: Hashable {
        var width: Int, height: Int, format: OSType
    }

    private var session: VTPixelTransferSession?
    private var sessionColorSpace: ProjectColorSpace?
    private var pools: [Shape: CVPixelBufferPool] = [:]

    deinit {
        session.map(VTPixelTransferSessionInvalidate)
    }

    /// The frame in `colorSpace`: itself where it's in it already, or can't
    /// be converted.
    func conform(_ frame: CVPixelBuffer, to colorSpace: ProjectColorSpace) -> CVPixelBuffer {
        func tag(_ key: CFString) -> String {
            if let value = CVBufferCopyAttachment(frame, key, nil) as? String { return value }
            // Video that doesn't say is taken as Rec. 709.
            let assumed = key == kCVImageBufferColorPrimariesKey
                ? ProjectColorSpace.rec709.primaries : ProjectColorSpace.rec709.transferFunction
            CVBufferSetAttachment(frame, key, assumed as CFString, .shouldPropagate)
            return assumed
        }
        let primaries = tag(kCVImageBufferColorPrimariesKey), transferFunction = tag(kCVImageBufferTransferFunctionKey)
        guard primaries != colorSpace.primaries || transferFunction != colorSpace.transferFunction,
              let session = session(for: colorSpace), let converted = makeBuffer(like: frame),
              VTPixelTransferSessionTransferImage(session, from: frame, to: converted) == noErr else { return frame }
        return converted
    }

    private func session(for colorSpace: ProjectColorSpace) -> VTPixelTransferSession? {
        if session == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) }
        guard let session else { return nil }
        if sessionColorSpace != colorSpace {
            for (key, value) in [
                (kVTPixelTransferPropertyKey_DestinationColorPrimaries, colorSpace.primaries),
                (kVTPixelTransferPropertyKey_DestinationTransferFunction, colorSpace.transferFunction),
                (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, colorSpace.matrix),
            ] { VTSessionSetProperty(session, key: key, value: value as CFString) }
            sessionColorSpace = colorSpace
        }
        return session
    }

    private func makeBuffer(like frame: CVPixelBuffer) -> CVPixelBuffer? {
        let shape = Shape(
            width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame), format: CVPixelBufferGetPixelFormatType(frame)
        )
        if pools[shape] == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: shape.format, kCVPixelBufferWidthKey: shape.width,
                kCVPixelBufferHeightKey: shape.height, kCVPixelBufferMetalCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            pools[shape] = pool
        }
        guard let pool = pools[shape] else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }
}
