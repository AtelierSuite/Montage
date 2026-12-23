import Foundation
import MontageEngine

/// A transition's kind and direction, as other editors name them.
struct TransitionStyle: Equatable {
    var kind: ClipTransition.Kind
    var direction: ClipTransition.Direction = .left

    static let crossDissolve = TransitionStyle(kind: .crossDissolve)

    init(kind: ClipTransition.Kind, direction: ClipTransition.Direction = .left) {
        self.kind = kind
        self.direction = direction
    }

    init(_ transition: ClipTransition) {
        self.init(kind: transition.kind, direction: transition.direction)
    }

    private static let kinds: [String: ClipTransition.Kind] = [
        "cross dissolve": .crossDissolve, "dissolve": .crossDissolve, "video dissolve": .crossDissolve, "crossdissolve": .crossDissolve,
        "dip to black": .fadeThroughBlack, "fade through black": .fadeThroughBlack, "dip to color": .fadeThroughBlack,
        "dip to color dissolve": .fadeThroughBlack, "fade to color": .fadeThroughBlack,
        "dip to white": .fadeThroughWhite, "fade through white": .fadeThroughWhite,
        "wipe": .wipe, "edge wipe": .wipe, "linear wipe": .wipe,
        "push": .push, "push slide": .push,
        "slide": .slide,
    ]

    /// The transition another editor's name is for, or nil if Montage has
    /// none like it. Without a direction in its name, it moves right, as
    /// most editors have it unless changed.
    init?(named name: String?) {
        var words = (name ?? "").lowercased().split { $0.isWhitespace || $0 == "_" }.map(String.init)
        var direction = ClipTransition.Direction.right
        if words.count > 1, let last = words.last.flatMap(ClipTransition.Direction.init(rawValue:)) {
            direction = last
            words.removeLast()
        }
        guard let kind = Self.kinds[words.joined(separator: " ")] else { return nil }
        self.init(kind: kind, direction: kind.hasDirection ? direction : .left)
    }

    /// A SMPTE wipe code, of the ones that are a straight edge: 1 across,
    /// from the left, and 2 down, from the top.
    init?(wipeCode code: Int, isReversed: Bool = false) {
        switch code {
        case 1: self.init(kind: .wipe, direction: isReversed ? .left : .right)
        case 2: self.init(kind: .wipe, direction: isReversed ? .up : .down)
        default: return nil
        }
    }

    var wipeCode: (code: Int, isReversed: Bool)? {
        guard kind == .wipe else { return nil }
        return switch direction {
        case .right: (1, false)
        case .left: (1, true)
        case .down: (2, false)
        case .up: (2, true)
        }
    }

    /// A name other editors know the transition by, which `init(named:)`
    /// reads back.
    var name: String {
        let base = switch kind {
        case .crossDissolve: "Cross Dissolve"
        case .fadeThroughBlack: "Dip to Black"
        case .fadeThroughWhite: "Dip to White"
        case .wipe: "Wipe"
        case .push: "Push"
        case .slide: "Slide"
        }
        return kind.hasDirection ? "\(base) \(direction.rawValue.capitalized)" : base
    }
}
