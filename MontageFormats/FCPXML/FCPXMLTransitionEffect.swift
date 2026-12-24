import Foundation
import MontageEngine

/// Final Cut's own transition for each of Montage's, by its effect's ID and
/// the parameters that set its kind, direction and colour.
struct FCPXMLTransitionEffect {
    typealias Parameter = (name: String, key: String, value: String)

    static let crossDissolveUID = "FxPlug:4731E73A-8DAC-4113-9A30-AE85B1761265"
    static let fadeToColorUID = "FxPlug:F779C565-486D-4633-8035-0374B4DB8F5C"
    static let wipeUID = "FxPlug:857E2FBA-98DB-411B-A88C-CE6ABC1F65D8"
    static let slideUID = "FxPlug:6AAB0D54-FCD8-4EBD-A62D-D352A5ED1648"

    /// In the order Final Cut numbers them.
    private static let directions: [ClipTransition.Direction] = [.left, .up, .right, .down]

    let name: String
    let uid: String
    let parameters: [Parameter]

    init(_ style: TransitionStyle) {
        let index = Self.directions.firstIndex(of: style.direction) ?? 0
        let direction = "\(index) (\(style.direction.rawValue.capitalized))"
        switch style.kind {
        case .crossDissolve: (name, uid, parameters) = ("Cross Dissolve", Self.crossDissolveUID, [])
        case .fadeThroughBlack: (name, uid, parameters) = ("Fade To Color", Self.fadeToColorUID, [("Color", "3", "0 0 0 1")])
        case .fadeThroughWhite: (name, uid, parameters) = ("Fade To Color", Self.fadeToColorUID, [("Color", "3", "1 1 1 1")])
        case .wipe: (name, uid, parameters) = ("Wipe", Self.wipeUID, [("Direction", "13", direction)])
        case .push: (name, uid, parameters) = ("Slide", Self.slideUID, [("Type", "5", "2 (Slide Push)"), ("Direction", "4", direction)])
        case .slide: (name, uid, parameters) = ("Slide", Self.slideUID, [("Type", "5", "0 (Slide In)"), ("Direction", "4", direction)])
        }
    }

    /// Montage's transition for one in a file, or nil if it has none like it.
    static func style(uid: String?, names: [String?], parameters: [MarkupElement]) -> TransitionStyle? {
        func value(_ name: String) -> String? {
            parameters.first { $0["name"]?.lowercased() == name }?["value"]
        }
        func number(_ name: String) -> Int? {
            value(name)?.split(separator: " ").first.flatMap { Int($0) }
        }
        let named = names.lazy.compactMap { TransitionStyle(named: $0) }.first
        let kind: ClipTransition.Kind
        switch uid {
        case crossDissolveUID: return .crossDissolve
        case fadeToColorUID: kind = .fadeThroughBlack
        case wipeUID: kind = .wipe
        case slideUID: kind = .slide
        default:
            guard let named else { return nil }
            kind = named.kind
        }
        switch kind {
        case .crossDissolve, .fadeThroughWhite:
            return TransitionStyle(kind: kind)
        case .fadeThroughBlack:
            guard let color = value("color")?.split(separator: " ").compactMap({ Double($0) }), color.count >= 3 else {
                return TransitionStyle(kind: kind)
            }
            let brightness = (color[0] + color[1] + color[2]) / 3
            return TransitionStyle(kind: brightness > 0.5 ? .fadeThroughWhite : .fadeThroughBlack)
        case .wipe, .push, .slide:
            let direction = number("direction").flatMap { directions.indices.contains($0) ? directions[$0] : nil } ?? .left
            // Slide's types: the incoming picture slides in, the outgoing out, or both.
            switch (kind, number("type")) {
            case (.slide, 1): return nil
            case (.slide, 2): return TransitionStyle(kind: .push, direction: direction)
            default: return TransitionStyle(kind: kind, direction: direction)
            }
        }
    }
}
