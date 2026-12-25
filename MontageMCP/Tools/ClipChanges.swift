import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine

/// The settings of a clip that a tool can change, by the names agents know them by.
enum ClipChanges {
    static let common: [String: JSON] = [
        "opacity": Schema.number("0 to 1", 0...1),
        "x": Schema.number("The picture's centre across the frame: 0 is the left edge, 0.5 the middle, 1 the right", -2...3),
        "y": Schema.number("The picture's centre down the frame: 0 is the top, 0.5 the middle, 1 the bottom", -2...3),
        "scale": Schema.number("1 is normal size", 0.01...20),
        "rotation": Schema.number("Degrees clockwise", -3600...3600),
        "blend_mode": Schema.choice(BlendMode.allCases.map(\.rawValue)),
    ]

    static let media: [String: JSON] = [
        "volume": Schema.number("1 is the media's own level, 0 is silent", 0...1),
        "fade_in": Schema.number("Seconds the sound takes to fade in", 0...3600),
        "fade_out": Schema.number("Seconds the sound takes to fade out", 0...3600),
        "fit": Schema.choice(FrameFit.allCases.map(\.rawValue), "How a picture of another shape goes in the frame"),
        "crop": Schema.object([
            "left": Schema.number(nil, 0...1), "right": Schema.number(nil, 0...1),
            "top": Schema.number(nil, 0...1), "bottom": Schema.number(nil, 0...1),
        ], "How much to cut off each edge, as a fraction of the picture"),
        "speed": Schema.number("1 is normal, 2 twice as fast. The clip gets shorter or longer to match", 0.05...20),
        "reversed": Schema.boolean("Play backwards"),
        "color": Schema.object([
            "exposure": Schema.number("Stops; 0 is unchanged", -3...3),
            "brightness": Schema.number("0 is unchanged", -0.5...0.5),
            "contrast": Schema.number("1 is unchanged", 0.25...2),
            "saturation": Schema.number("1 is unchanged, 0 is greyscale", 0...2),
            "temperature": Schema.number("Kelvin; 6500 is unchanged, higher is warmer", 2000...15_000),
            "tint": Schema.number("0 is unchanged, higher is more magenta", -100...100),
        ], "Colour correction. Settings left out stay as they are"),
    ]

    static let text: [String: JSON] = [
        "text": Schema.string("The words. Lines break at \\n"),
        "font": Schema.string("Font family, such as Helvetica Neue"),
        "font_size": Schema.number("In the frame's pixels", 1...2000),
        "font_weight": Schema.choice(FontWeight.allCases.map(\.rawValue)),
        "italic": Schema.boolean(),
        "alignment": Schema.choice(TextAlignment.allCases.map(\.rawValue)),
        "background_color": Schema.string("A box behind the words: #RRGGBB or #RRGGBBAA, or an empty string for none"),
    ]

    static let shape: [String: JSON] = [
        "width": Schema.number("In the frame's pixels", 0...20_000),
        "height": Schema.number("In the frame's pixels", 0...20_000),
        "corner_radius": Schema.number("For a roundedRectangle, in the frame's pixels", 0...10_000),
    ]

    static let layer: [String: JSON] = [
        "fill_color": Schema.string("#RRGGBB or #RRGGBBAA"),
        "stroke_color": Schema.string("The outline: #RRGGBB or #RRGGBBAA, or an empty string for none"),
        "stroke_width": Schema.number("In the frame's pixels", 0...500),
        "shadow": Schema.boolean(),
    ]

    static func merged(_ groups: [String: JSON]...) -> [String: JSON] {
        groups.reduce(into: [:]) { $0.merge($1) { $1 } }
    }

    /// Changes a clip. Set outright, a setting loses any keyframes it had.
    static func apply(_ changes: JSON, to id: Clip.ID, in project: inout Project, ripple: Bool = false) throws {
        guard let clip = project.clip(id: id)?.clip else { return }
        let given = Set((changes.object ?? [:]).keys)
        try refuse(given, media, unless: clip.mediaID != nil, "text and shapes don't have")
        try refuse(given, text, unless: clip.content.text != nil, "only text has")
        try refuse(given, shape, unless: clip.content.shape != nil, "only shapes have")
        try refuse(given, layer, unless: clip.content.isGenerated, "only text and shapes have")

        if let speed = changes["speed"].double {
            guard let speed = ClipSpeed(rate: speed), project.canChangeSpeed(of: id) else {
                throw ToolError("Clip \(id.short) is a still, so it has no speed. Trim it to change its length.")
            }
            project.setSpeed(speed, ofClip: id, ripple: ripple)
            for linked in project.linkedClips(of: id) where !project.isClipLocked(linked.id) {
                project.setSpeed(speed, ofClip: linked.id, ripple: ripple)
            }
        }
        if let reversed = changes["reversed"].bool {
            guard project.canChangeSpeed(of: id) else { throw ToolError("Clip \(id.short) is a still, so it can't be reversed.") }
            project.setReversed(reversed, ofClip: id)
        }

        var failure: Error?
        project.updateClip(id) { clip in
            do {
                try change(&clip, changes)
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }

    private static func refuse(_ given: Set<String>, _ group: [String: JSON], unless allowed: Bool, _ reason: String) throws {
        let wrong = given.intersection(group.keys).sorted()
        guard !allowed, !wrong.isEmpty else { return }
        throw ToolError("Can't set \(wrong.joined(separator: ", ")) on this clip: \(reason) that.")
    }

    private static func change(_ clip: inout Clip, _ changes: JSON) throws {
        if let opacity = changes["opacity"].double { clip.opacity = Animatable(opacity) }
        if !changes["x"].isNull || !changes["y"].isNull {
            clip.kenBurns = nil
            var position = clip.transform.position.value(at: .zero)
            if let x = changes["x"].double { position.x = x }
            if let y = changes["y"].double { position.y = y }
            clip.transform.position = Animatable(position)
        }
        if let scale = changes["scale"].double {
            clip.kenBurns = nil
            clip.transform.scale = Animatable(scale)
        }
        if let rotation = changes["rotation"].double { clip.transform.rotation = Animatable(rotation) }
        if let mode = changes["blend_mode"].string.flatMap(BlendMode.init(rawValue:)) { clip.blendMode = mode }

        if let volume = changes["volume"].double { clip.volume = Animatable(volume) }
        if let fade = changes["fade_in"].double { clip.audioFadeIn = min(CMTime(mediaSeconds: fade), clip.duration) }
        if let fade = changes["fade_out"].double { clip.audioFadeOut = min(CMTime(mediaSeconds: fade), clip.duration) }
        if let fit = changes["fit"].string.flatMap(FrameFit.init(rawValue:)) { clip.fit = fit }
        if let left = changes["crop"]["left"].double { clip.crop.left = Animatable(left) }
        if let right = changes["crop"]["right"].double { clip.crop.right = Animatable(right) }
        if let top = changes["crop"]["top"].double { clip.crop.top = Animatable(top) }
        if let bottom = changes["crop"]["bottom"].double { clip.crop.bottom = Animatable(bottom) }
        if !changes["color"].isNull { correct(&clip, changes["color"]) }

        if case .text(var text) = clip.content {
            try change(&text, changes)
            clip.content = .text(text)
        }
        if case .shape(var shape) = clip.content {
            try change(&shape, changes)
            clip.content = .shape(shape)
        }
    }

    private static func correct(_ clip: inout Clip, _ changes: JSON) {
        let index = clip.effects.firstIndex { if case .colorCorrection = $0.kind { true } else { false } }
        var correction = ColorCorrection()
        if let index, case .colorCorrection(let existing) = clip.effects[index].kind { correction = existing }
        if let value = changes["exposure"].double { correction.exposure = Animatable(value) }
        if let value = changes["brightness"].double { correction.brightness = Animatable(value) }
        if let value = changes["contrast"].double { correction.contrast = Animatable(value) }
        if let value = changes["saturation"].double { correction.saturation = Animatable(value) }
        if let value = changes["temperature"].double { correction.temperature = Animatable(value) }
        if let value = changes["tint"].double { correction.tint = Animatable(value) }
        if let index {
            clip.effects[index].kind = .colorCorrection(correction)
        } else {
            clip.effects.append(Effect(.colorCorrection(correction)))
        }
    }

    private static func change(_ text: inout TextContent, _ changes: JSON) throws {
        if let words = changes["text"].string { text.replaceString(with: words) }
        if let font = changes["font"].string { text.style.fontFamily = font }
        if let size = changes["font_size"].double { text.style.fontSize = Animatable(size) }
        if let weight = changes["font_weight"].string.flatMap(FontWeight.init(rawValue:)) { text.style.weight = weight }
        if let italic = changes["italic"].bool { text.style.isItalic = italic }
        if let alignment = changes["alignment"].string.flatMap(TextAlignment.init(rawValue:)) { text.style.alignment = alignment }
        if let color = changes["background_color"].string {
            text.style.background.isEnabled = !color.isEmpty
            if !color.isEmpty { text.style.background.color = Animatable(try RGBAColor(hex: color)) }
        }
        try change(&text.style.fill, &text.style.outline, &text.style.shadow, changes)
    }

    private static func change(_ shape: inout ShapeContent, _ changes: JSON) throws {
        var size = shape.size.value(at: .zero)
        if let width = changes["width"].double { size.width = width }
        if let height = changes["height"].double { size.height = height }
        if size != shape.size.value(at: .zero) { shape.size = Animatable(size) }
        if let radius = changes["corner_radius"].double { shape.cornerRadius = Animatable(radius) }
        try change(&shape.fill, &shape.stroke, &shape.shadow, changes)
    }

    private static func change(
        _ fill: inout LayerFill, _ stroke: inout LayerStroke, _ shadow: inout LayerShadow, _ changes: JSON
    ) throws {
        if let color = changes["fill_color"].string {
            fill.style = .solid
            fill.color = Animatable(try RGBAColor(hex: color))
        }
        if let color = changes["stroke_color"].string {
            stroke.isEnabled = !color.isEmpty
            if !color.isEmpty { stroke.color = Animatable(try RGBAColor(hex: color)) }
        }
        if let width = changes["stroke_width"].double {
            stroke.width = Animatable(width)
            if changes["stroke_color"].isNull { stroke.isEnabled = width > 0 }
        }
        if let isOn = changes["shadow"].bool { shadow.isEnabled = isOn }
    }
}
