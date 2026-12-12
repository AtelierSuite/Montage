import Foundation

/// An effect applied to a clip. Effects run in the order the clip lists
/// them; every parameter is `Animatable`, so any of them can be keyframed.
public struct Effect: Identifiable, Equatable, Sendable, Codable {
    public var id: UUID
    /// Turned off, the effect stays on the clip but is skipped.
    public var isEnabled: Bool
    public var kind: Kind
    /// Limits a video effect to part of the picture; nil applies it to all
    /// of it.
    public var mask: Mask?

    public init(id: UUID = UUID(), isEnabled: Bool = true, _ kind: Kind, mask: Mask? = nil) {
        self.id = id
        self.isEnabled = isEnabled
        self.kind = kind
        self.mask = mask
    }

    public enum Kind: Equatable, Sendable {
        // Video
        case colorCorrection(ColorCorrection)
        case mosaic(Mosaic)
        // Audio
        case gain(Gain)
        case pan(Pan)
        case equalizer(Equalizer)
        case delay(Delay)
        case reverb(Reverb)
        // Imported
        case unsupported(UnsupportedEffect)

        /// Whether the effect changes the picture rather than the sound.
        public var isVideo: Bool {
            switch self {
            case .colorCorrection, .mosaic: true
            case .gain, .pan, .equalizer, .delay, .reverb: false
            case .unsupported(let effect): effect.isVideo
            }
        }

        /// Whether the effect keeps sounding after the clip ends, so the
        /// composition has to leave room for its tail.
        public var hasTail: Bool {
            switch self {
            case .delay, .reverb: true
            default: false
            }
        }
    }
}

// Written as `{"type": "mosaic", "parameters": {...}}`, so the file names
// each effect plainly and a new kind's parameters can come and go freely.
extension Effect.Kind: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, parameters, isVideo
    }

    private enum KindType: String, Codable {
        case colorCorrection, mosaic, gain, pan, equalizer, delay, reverb, unsupported
    }

    /// The `UnsupportedEffect.format` of a kind of effect from a later build.
    static let laterBuildFormat = "montage"

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        guard let kindType = KindType(rawValue: type) else {
            // Kept as it was, to be written back for the build that knows it.
            let parameters = try container.decodeIfPresent(JSONValue.self, forKey: .parameters)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let original = try parameters.flatMap { String(data: try encoder.encode($0), encoding: .utf8) }
            self = .unsupported(UnsupportedEffect(
                format: Self.laterBuildFormat, identifier: type, name: type,
                isVideo: try container.decode(.isVideo, or: true), original: original
            ))
            return
        }
        switch kindType {
        case .colorCorrection: self = .colorCorrection(try container.decode(ColorCorrection.self, forKey: .parameters))
        case .mosaic: self = .mosaic(try container.decode(Mosaic.self, forKey: .parameters))
        case .gain: self = .gain(try container.decode(Gain.self, forKey: .parameters))
        case .pan: self = .pan(try container.decode(Pan.self, forKey: .parameters))
        case .equalizer: self = .equalizer(try container.decode(Equalizer.self, forKey: .parameters))
        case .delay: self = .delay(try container.decode(Delay.self, forKey: .parameters))
        case .reverb: self = .reverb(try container.decode(Reverb.self, forKey: .parameters))
        case .unsupported: self = .unsupported(try container.decode(UnsupportedEffect.self, forKey: .parameters))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // So a build that doesn't know the kind still files it rightly.
        try container.encode(isVideo, forKey: .isVideo)
        switch self {
        case .colorCorrection(let parameters):
            try container.encode(KindType.colorCorrection, forKey: .type)
            try container.encode(parameters, forKey: .parameters)
        case .mosaic(let parameters):
            try container.encode(KindType.mosaic, forKey: .type)
            try container.encode(parameters, forKey: .parameters)
        case .gain(let parameters):
            try container.encode(KindType.gain, forKey: .type)
            try container.encode(parameters, forKey: .parameters)
        case .pan(let parameters):
            try container.encode(KindType.pan, forKey: .type)
            try container.encode(parameters, forKey: .parameters)
        case .equalizer(let parameters):
            try container.encode(KindType.equalizer, forKey: .type)
            try container.encode(parameters, forKey: .parameters)
        case .delay(let parameters):
            try container.encode(KindType.delay, forKey: .type)
            try container.encode(parameters, forKey: .parameters)
        case .reverb(let parameters):
            try container.encode(KindType.reverb, forKey: .type)
            try container.encode(parameters, forKey: .parameters)
        case .unsupported(let effect) where effect.format == Self.laterBuildFormat:
            try container.encode(effect.identifier, forKey: .type)
            if let original = effect.original?.data(using: .utf8) {
                try container.encode(try JSONDecoder().decode(JSONValue.self, from: original), forKey: .parameters)
            }
        case .unsupported(let parameters):
            try container.encode(KindType.unsupported, forKey: .type)
            try container.encode(parameters, forKey: .parameters)
        }
    }
}

// MARK: - Video effects
//
// `ColorCorrection` and `Mosaic` are in files of their own.

// MARK: - Audio effects

public struct Gain: Equatable, Sendable, Codable {
    /// In decibels; 0 is unchanged.
    public var decibels = Animatable(0.0)

    public init() {}
}

public struct Pan: Equatable, Sendable, Codable {
    /// -1 is fully left, 0 is centred, 1 is fully right.
    public var position = Animatable(0.0)

    public init() {}
}

public struct Equalizer: Equatable, Sendable, Codable {
    public struct Band: Equatable, Sendable, Codable {
        /// In hertz.
        public var frequency: Animatable<Double>
        /// In decibels; 0 is flat.
        public var gain: Animatable<Double>
        public var bandwidth: Animatable<Double>

        public init(frequency: Double, gain: Double = 0, bandwidth: Double = 1) {
            self.frequency = Animatable(frequency)
            self.gain = Animatable(gain)
            self.bandwidth = Animatable(bandwidth)
        }
    }

    public var bands: [Band] = [100, 400, 1600, 6400].map { Band(frequency: $0) }

    public init() {}
}

public struct Delay: Equatable, Sendable, Codable {
    /// In seconds.
    public var time = Animatable(0.25)
    /// 0 to 1: how much of each echo comes back as the next.
    public var feedback = Animatable(0.3)
    /// 0 is all dry, 1 is all echo.
    public var mix = Animatable(0.3)

    public init() {}
}

public struct Reverb: Equatable, Sendable, Codable {
    public enum Room: String, Equatable, Sendable, Codable {
        case smallRoom, mediumRoom, largeHall, cathedral, plate
    }

    public var room: Room = .mediumRoom
    /// 0 is all dry, 1 is all reverb.
    public var mix = Animatable(0.25)

    public init() {}
}

extension Gain {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        decibels = try container.decode(.decibels, or: decibels)
    }
}

extension Pan {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        position = try container.decode(.position, or: position)
    }
}

extension Equalizer {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        bands = try container.decode(.bands, or: bands)
    }
}

extension Equalizer.Band {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(frequency: 1000)
        frequency = try container.decode(.frequency, or: frequency)
        gain = try container.decode(.gain, or: gain)
        bandwidth = try container.decode(.bandwidth, or: bandwidth)
    }
}

extension Delay {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        time = try container.decode(.time, or: time)
        feedback = try container.decode(.feedback, or: feedback)
        mix = try container.decode(.mix, or: mix)
    }
}

extension Reverb {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        room = try container.decode(.room, or: room)
        mix = try container.decode(.mix, or: mix)
    }
}
