import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine

/// A project as agents read it: times in seconds, and only what isn't as it would be left alone.
extension Project {
    func summary(missingMedia: Set<MediaItem.ID> = []) -> JSON {
        [
            "settings": settings.json, "duration": JSON(seconds: duration.seconds),
            "media": .array(media.map { summary(of: $0, isMissing: missingMedia.contains($0.id)) }),
            "tracks": .array(tracks.map(summary(of:))),
            "transitions": .array(placedTransitions().map(\.transition.summary)),
            "markers": .array(markers.map {
                ["id": JSON(id: $0.id), "time": JSON(seconds: $0.time.seconds), "name": .string($0.name), "color": .string($0.color.rawValue)]
            }),
            "captions": .array(captions.captions.map(\.summary)),
        ]
    }

    func summary(of item: MediaItem, isMissing: Bool = false) -> JSON {
        var members: [String: JSON] = ["id": JSON(id: item.id), "name": .string(item.name), "kind": .string(item.kind.rawValue)]
        let metadata = item.metadata
        if item.kind != .image { members["duration"] = JSON(seconds: metadata.duration.seconds) }
        if metadata.hasVideo {
            members["width"] = .number(metadata.presentationSize.width)
            members["height"] = .number(metadata.presentationSize.height)
        }
        if metadata.nominalFrameRate > 0 { members["frame_rate"] = JSON(seconds: metadata.nominalFrameRate) }
        if item.kind == .video { members["has_audio"] = .bool(metadata.hasAudio) }
        if metadata.isHDR { members["hdr"] = true }
        if let bin = bins.first(where: { $0.id == item.binID }) { members["bin"] = .string(bin.name) }
        if isMissing { members["file_missing"] = true }
        return .object(members)
    }

    private func summary(of track: Track) -> JSON {
        var members: [String: JSON] = [
            "id": JSON(id: track.id), "kind": .string(track.kind.rawValue), "clips": .array(track.clips.map(summary(of:))),
        ]
        if let name = track.name { members["name"] = .string(name) }
        if track.isMuted { members["muted"] = true }
        if track.isHidden { members["hidden"] = true }
        if track.isLocked { members["locked"] = true }
        if track.isSolo { members["solo"] = true }
        return .object(members)
    }

    func summary(of clip: Clip) -> JSON {
        var members: [String: JSON] = [
            "id": JSON(id: clip.id), "start": JSON(seconds: clip.timelineStart.seconds), "end": JSON(seconds: clip.timelineRange.end.seconds),
        ]
        switch clip.content {
        case .media(let id):
            members["media_id"] = JSON(id: id)
            if let freezeTime = clip.freezeTime {
                members["freeze_frame_at"] = JSON(seconds: freezeTime.seconds)
            } else {
                members["source_start"] = JSON(seconds: clip.sourceRange.start.seconds)
                members["source_end"] = JSON(seconds: clip.sourceRange.end.seconds)
            }
        case .image(let id): members["media_id"] = JSON(id: id)
        case .text(let text): members.merge(text.summary) { $1 }
        case .shape(let shape): members.merge(shape.summary) { $1 }
        }

        let plain = Clip(content: clip.content, sourceRange: clip.sourceRange)
        if clip.opacity != plain.opacity { members["opacity"] = clip.opacity.summary(JSON.init(seconds:)) }
        if clip.volume != plain.volume { members["volume"] = clip.volume.summary(JSON.init(seconds:)) }
        if clip.transform.position != plain.transform.position {
            members["position"] = clip.transform.position.summary { ["x": JSON(seconds: $0.x), "y": JSON(seconds: $0.y)] }
        }
        if clip.transform.scale != plain.transform.scale { members["scale"] = clip.transform.scale.summary(JSON.init(seconds:)) }
        if clip.transform.rotation != plain.transform.rotation {
            members["rotation"] = clip.transform.rotation.summary(JSON.init(seconds:))
        }
        if clip.blendMode != plain.blendMode { members["blend_mode"] = .string(clip.blendMode.rawValue) }
        if clip.mediaID != nil, clip.fit != plain.fit { members["fit"] = .string(clip.fit.rawValue) }
        if !clip.speed.isNormal { members["speed"] = JSON(seconds: clip.speed.rate) }
        if clip.speedCurve != nil { members["speed_varies"] = true }
        if clip.isReversed { members["reversed"] = true }
        if clip.audioFadeIn > .zero { members["fade_in"] = JSON(seconds: clip.audioFadeIn.seconds) }
        if clip.audioFadeOut > .zero { members["fade_out"] = JSON(seconds: clip.audioFadeOut.seconds) }
        if clip.isAudioDetached { members["audio_detached"] = true }
        let linked = linkedClips(of: clip.id)
        if !linked.isEmpty { members["linked_clip_ids"] = JSON(ids: linked.map(\.id)) }
        if !clip.crop.isEmpty {
            members["crop"] = [
                "left": clip.crop.left.summary(JSON.init(seconds:)), "right": clip.crop.right.summary(JSON.init(seconds:)),
                "top": clip.crop.top.summary(JSON.init(seconds:)), "bottom": clip.crop.bottom.summary(JSON.init(seconds:)),
            ]
        }
        if !clip.effects.isEmpty { members["effects"] = .array(clip.effects.map(\.summary)) }
        return .object(members)
    }
}

extension ProjectSettings {
    var json: JSON {
        [
            "width": .number(renderSize.width), "height": .number(renderSize.height),
            "frame_rate": .number((frameRate * 1000).rounded() / 1000), "color_space": .string(colorSpace.rawValue),
        ]
    }
}

extension PlacedTransition {
    var summary: JSON {
        var members: [String: JSON] = [
            "kind": .string(kind.rawValue), "from_clip_id": JSON(id: outgoing.id), "to_clip_id": JSON(id: incoming.id),
            "at": JSON(seconds: cut.seconds), "duration": JSON(seconds: timelineRange.duration.seconds),
        ]
        if kind.hasDirection { members["direction"] = .string(direction.rawValue) }
        return .object(members)
    }
}

extension Caption {
    var summary: JSON {
        [
            "id": JSON(id: id), "start": JSON(seconds: timelineRange.start.seconds), "end": JSON(seconds: timelineRange.end.seconds),
            "text": .string(text),
        ]
    }
}

extension MontageEngine.Animatable {
    /// The value, or the keyframes, timed from the clip's start.
    func summary(_ json: (Value) -> JSON) -> JSON {
        guard isAnimated else { return json(value) }
        return ["keyframes": .array(keyframes.map {
            ["time": JSON(seconds: $0.time.seconds), "value": json($0.value), "interpolation": .string($0.interpolation.toolName)]
        })]
    }
}

extension Interpolation {
    static let toolNames: [(name: String, interpolation: Interpolation)] = [
        ("linear", .linear), ("hold", .hold), ("easeIn", .easeIn), ("easeOut", .easeOut), ("easeInOut", .easeInOut),
    ]

    var toolName: String { Self.toolNames.first { $0.interpolation == self }?.name ?? "custom" }
}

extension Effect {
    fileprivate var summary: JSON {
        var members: [String: JSON] = [:]
        switch kind {
        case .colorCorrection(let correction):
            members["kind"] = "color"
            let neutral = ColorCorrection()
            for (name, value, plain) in [
                ("exposure", correction.exposure, neutral.exposure), ("brightness", correction.brightness, neutral.brightness),
                ("contrast", correction.contrast, neutral.contrast), ("saturation", correction.saturation, neutral.saturation),
                ("temperature", correction.temperature, neutral.temperature), ("tint", correction.tint, neutral.tint),
            ] where value != plain { members[name] = value.summary(JSON.init(seconds:)) }
            if correction.lift != neutral.lift || correction.gamma != neutral.gamma || correction.gain != neutral.gain {
                members["graded"] = true
            }
            if let lut = correction.lut { members["lut"] = .string(lut.name) }
        case .mosaic: members["kind"] = "mosaic"
        case .gain: members["kind"] = "gain"
        case .pan: members["kind"] = "pan"
        case .equalizer: members["kind"] = "equalizer"
        case .delay: members["kind"] = "delay"
        case .reverb: members["kind"] = "reverb"
        case .unsupported: members["kind"] = "unsupported"
        }
        if !isEnabled { members["enabled"] = false }
        if mask != nil { members["masked"] = true }
        return .object(members)
    }
}

extension TextContent {
    fileprivate var summary: [String: JSON] {
        var members: [String: JSON] = [
            "text": .string(string), "font": .string(style.fontFamily), "font_size": style.fontSize.summary(JSON.init(seconds:)),
            "font_weight": .string(style.weight.rawValue), "alignment": .string(style.alignment.rawValue),
        ]
        if style.isItalic { members["italic"] = true }
        if style.background.isEnabled { members["background_color"] = style.background.color.summary { .string($0.hex) } }
        members.merge(layerSummary(style.fill, style.outline, style.shadow)) { $1 }
        return members
    }
}

extension ShapeContent {
    fileprivate var summary: [String: JSON] {
        let size = size.value(at: .zero)
        var members: [String: JSON] = ["shape": .string(kind.rawValue), "width": JSON(seconds: size.width), "height": JSON(seconds: size.height)]
        if kind == .roundedRectangle { members["corner_radius"] = cornerRadius.summary(JSON.init(seconds:)) }
        members.merge(layerSummary(fill, stroke, shadow)) { $1 }
        return members
    }
}

private func layerSummary(_ fill: LayerFill, _ stroke: LayerStroke, _ shadow: LayerShadow) -> [String: JSON] {
    var members: [String: JSON] = [:]
    if fill.style != .none { members["fill_color"] = fill.color.summary { .string($0.hex) } }
    if fill.isGradient { members["fill_end_color"] = fill.endColor.summary { .string($0.hex) } }
    if stroke.isEnabled {
        members["stroke_color"] = stroke.color.summary { .string($0.hex) }
        members["stroke_width"] = stroke.width.summary(JSON.init(seconds:))
    }
    if shadow.isEnabled { members["shadow"] = true }
    return members
}
