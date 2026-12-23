import Foundation

/// The colours a project is put together in. Video in any other is converted
/// to it: HDR is tone-mapped to fit Rec. 709, and SDR sits in HLG with its
/// white at the level of a white page, leaving the range above for light.
public enum ProjectColorSpace: String, CaseIterable, Codable, Hashable, Sendable {
    /// Standard dynamic range, as HD video is.
    case rec709
    /// Rec. 2020 with Hybrid Log-Gamma, as phones record HDR.
    case hlg

    public var isHDR: Bool { self == .hlg }
}
