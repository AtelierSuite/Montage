/// A setting whose saved value a later build may have added: one this build
/// doesn't know reads as `fallback`, so the project still opens.
protocol FallbackDecodable: RawRepresentable<String>, Decodable {
    static var fallback: Self { get }
}

extension FallbackDecodable {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .fallback
    }
}

extension BlendMode: FallbackDecodable { static var fallback: BlendMode { .normal } }
extension FrameFit: FallbackDecodable { static var fallback: FrameFit { .fit } }
extension Mask.Shape: FallbackDecodable { static var fallback: Mask.Shape { .rectangle } }
extension ShapeContent.Kind: FallbackDecodable { static var fallback: ShapeContent.Kind { .rectangle } }
extension Mosaic.Style: FallbackDecodable { static var fallback: Mosaic.Style { .pixelate } }
extension Reverb.Room: FallbackDecodable { static var fallback: Reverb.Room { .mediumRoom } }
extension LayerFill.Style: FallbackDecodable { static var fallback: LayerFill.Style { .solid } }
extension LayerStroke.Dash: FallbackDecodable { static var fallback: LayerStroke.Dash { .solid } }
extension LayerStroke.Cap: FallbackDecodable { static var fallback: LayerStroke.Cap { .butt } }
extension LayerStroke.Join: FallbackDecodable { static var fallback: LayerStroke.Join { .miter } }
extension FontWeight: FallbackDecodable { static var fallback: FontWeight { .regular } }
extension TextAlignment: FallbackDecodable { static var fallback: TextAlignment { .center } }
extension ClipTransition.Kind: FallbackDecodable { static var fallback: ClipTransition.Kind { .crossDissolve } }
