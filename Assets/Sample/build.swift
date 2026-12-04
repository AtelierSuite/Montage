// Writes the Horizons showreel project around the media render.swift makes.
// Usage: ./build.sh [en|ja] [package]   (see build.sh)

import CoreGraphics
import CoreMedia
import CryptoKit
import Foundation
import MontageEngine

let arguments = CommandLine.arguments
let japanese = arguments.count > 1 && arguments[1] == "ja"
let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let source = script.appendingPathComponent("Horizons.montage")
let package = arguments.count > 2 ? URL(fileURLWithPath: arguments[2]) : source

func t(_ en: String, _ ja: String) -> String { japanese ? ja : en }
let sans = japanese ? "Hiragino Sans" : "Avenir Next"
let serif = japanese ? "Hiragino Mincho ProN" : "Georgia"

func id(_ key: String) -> UUID {
    let bytes = Array(SHA256.hash(data: Data("horizons/\(key)".utf8)))
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6] & 0x0F | 0x50, bytes[7],
                       bytes[8] & 0x3F | 0x80, bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
}

func s(_ seconds: Double) -> CMTime { CMTime(value: CMTimeValue((seconds * 30).rounded()) * 20, timescale: 600) }

func keyed<V>(_ value: V, _ keys: [(Double, V)], _ curve: Interpolation = .easeInOut) -> Animatable<V> {
    Animatable(value, keyframes: keys.map { Keyframe(time: s($0.0), value: $0.1, interpolation: curve) })
}

func rgba(_ hex: UInt32, _ alpha: Double = 1) -> RGBAColor {
    RGBAColor(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

// MARK: - Media

var project = Project(settings: ProjectSettings(renderSize: CGSize(width: 1920, height: 1080), frameDuration: CMTime(value: 1, timescale: 30)))

let bins: [String: MediaBin] = [
    "scenes": MediaBin(id: id("bin/scenes"), name: t("Scenes", "シーン")),
    "overlays": MediaBin(id: id("bin/overlays"), name: t("Overlays", "オーバーレイ")),
    "stills": MediaBin(id: id("bin/stills"), name: t("Stills", "静止画")),
    "music": MediaBin(id: id("bin/music"), name: t("Music", "音楽")),
    "sound": MediaBin(id: id("bin/sound"), name: t("Sound", "サウンド")),
]
project.bins = ["scenes", "overlays", "stills", "music", "sound"].map { bins[$0]! }

var items: [String: MediaItem] = [:]
@MainActor func add(_ file: String, _ en: String, _ ja: String, bin: String) async throws {
    let url = source.appendingPathComponent("Media/\(file)")
    let probed = try await MediaProbe.probe(url)
    let item = MediaItem(id: id("media/\(file)"), name: t(en, ja), kind: probed.kind, location: .package(path: "Media/\(file)"),
                         metadata: probed.metadata, binID: bins[bin]!.id)
    items[file] = item
    project.media.append(item)
}

for (file, en, ja) in [
    ("leader.mp4", "Countdown Leader", "カウントダウン"), ("sunrise.mp4", "Mountain Sunrise", "山の日の出"),
    ("clouds.mp4", "Cloud Timelapse", "流れる雲"), ("balloons.mp4", "Hot-Air Balloons", "熱気球"), ("lake.mp4", "Misty Lake", "朝霧の湖"),
    ("turbines.mp4", "Wind Farm", "風車の丘"), ("ocean.mp4", "Sunset Sea", "夕暮れの海"), ("sailboat.mp4", "Sailboat", "ヨット"),
    ("underwater.mp4", "Under the Waves", "海の中"), ("train.mp4", "Train Window", "車窓"), ("desert.mp4", "Desert Caravan", "砂漠のキャラバン"),
    ("blossoms.mp4", "Cherry Blossoms", "桜"), ("fireflies.mp4", "Firefly Meadow", "ホタルの草原"), ("moonrise.mp4", "Moonrise", "月の出"),
    ("lighthouse.mp4", "Lighthouse", "灯台"), ("city.mp4", "City Lights", "夜の街"), ("rain.mp4", "Rainy Window", "雨の窓"),
    ("neon.mp4", "Neon Grid", "ネオングリッド"), ("hyperspace.mp4", "Warp Speed", "ワープ"), ("aurora.mp4", "Northern Lights", "オーロラ"),
    ("fireworks.mp4", "Fireworks", "花火"),
] { try await add(file, en, ja, bin: "scenes") }
for (file, en, ja) in [("light-leaks.mp4", "Light Leaks", "光漏れ"), ("bokeh.mp4", "Bokeh", "玉ボケ"), ("snowfall.mp4", "Snowfall", "雪")] {
    try await add(file, en, ja, bin: "overlays")
}
for (file, en, ja) in [("map.png", "Route Map", "旅の地図"), ("postcard.png", "Postcard", "絵はがき"), ("ticket.png", "Train Ticket", "切符"),
                       ("badge.png", "Badge", "バッジ")] {
    try await add(file, en, ja, bin: "stills")
}
for (file, en, ja) in [("music-dawn.m4a", "Morning Theme", "朝のテーマ"), ("music-journey.m4a", "On the Road", "旅の途中"),
                       ("music-night.m4a", "Night Drive", "ナイトドライブ")] {
    try await add(file, en, ja, bin: "music")
}
for (file, en, ja) in [
    ("narration-1.m4a", "Narration 1", "ナレーション1"), ("narration-2.m4a", "Narration 2", "ナレーション2"),
    ("narration-3.m4a", "Narration 3", "ナレーション3"), ("narration-4.m4a", "Narration 4", "ナレーション4"),
    ("narration-5.m4a", "Narration 5", "ナレーション5"), ("birds.m4a", "Birdsong", "鳥のさえずり"), ("ocean.m4a", "Waves", "波の音"),
    ("train.m4a", "Train Ride", "列車の音"), ("crickets.m4a", "Crickets", "虫の声"), ("rain.m4a", "Rain", "雨音"),
    ("whoosh.m4a", "Whoosh", "シュッ"), ("chime.m4a", "Chime", "チャイム"), ("shutter.m4a", "Shutter", "シャッター"),
    ("fireworks.m4a", "Fireworks Bangs", "花火の音"),
] { try await add(file, en, ja, bin: "sound") }

// MARK: - Clips

var clipCount = 0
func nextID() -> UUID {
    clipCount += 1
    return id("clip/\(clipCount)")
}

func media(_ file: String, at start: Double, from: Double = 0.5, length: Double, speed: Double = 1, opacity: Animatable<Double> = Animatable(1),
           volume: Animatable<Double> = Animatable(1), position: Animatable<CGPoint>? = nil, scale: Animatable<Double>? = nil,
           rotation: Animatable<Double>? = nil, blend: BlendMode = .normal, effects: [Effect] = [], fit: FrameFit = .fit) -> Clip {
    let item = items[file]!
    var clip = Clip(id: nextID(), content: item.content, sourceRange: CMTimeRange(start: s(from), duration: s(length * speed)),
                    timelineStart: s(start), volume: volume, opacity: opacity, blendMode: blend, effects: effects, fit: fit)
    if item.kind == .image {
        clip.sourceRange = CMTimeRange(start: .zero, duration: s(length))
    }
    if speed != 1, let rate = ClipSpeed(media: s(length * speed), timeline: s(length)) {
        clip.speed = rate
    }
    if let position { clip.transform.position = position }
    if let scale { clip.transform.scale = scale }
    if let rotation { clip.transform.rotation = rotation }
    return clip
}

func generated(_ content: ClipContent, at start: Double, length: Double, position: CGPoint = CGPoint(x: 0.5, y: 0.5),
               positionKeys: [(Double, CGPoint)] = [], scale: Animatable<Double> = Animatable(1), rotation: Animatable<Double> = Animatable(0),
               opacity: Animatable<Double>? = nil, blend: BlendMode = .normal) -> Clip {
    var clip = Clip(id: nextID(), content: content, sourceRange: CMTimeRange(start: .zero, duration: s(length)), timelineStart: s(start),
                    opacity: opacity ?? fade(length), blendMode: blend)
    clip.transform.position = keyed(position, positionKeys)
    clip.transform.scale = scale
    clip.transform.rotation = rotation
    return clip
}

func fade(_ length: Double, _ edge: Double = 0.5, to peak: Double = 1) -> Animatable<Double> {
    keyed(peak, [(0, 0), (edge, peak), (length - edge, peak), (length, 0)], .linear)
}

func text(_ runs: [TextRun], size: Double, weight: FontWeight = .bold, font: String = sans, italic: Bool = false,
          fill: LayerFill = LayerFill(color: .white), alignment: TextAlignment = .center, lineSpacing: Double = 0,
          letterSpacing: Animatable<Double> = Animatable(0), outline: LayerStroke = LayerStroke(), shadow: Bool = true,
          background: TextBackground = TextBackground(), wrap: Double = 0.9) -> ClipContent {
    var style = TextStyle(fontFamily: font, fontSize: size, weight: weight, isItalic: italic, fill: fill, alignment: alignment,
                          lineSpacing: lineSpacing, outline: outline,
                          shadow: LayerShadow(isEnabled: shadow, color: RGBAColor(white: 0, alpha: 0.45), blur: 16, offset: CGSize(width: 0, height: 4)),
                          background: background, wrapWidth: wrap)
    style.letterSpacing = letterSpacing
    return .text(TextContent(runs: runs, style: style))
}

func plain(_ string: String) -> [TextRun] { [TextRun(string)] }

func shape(_ kind: ShapeContent.Kind, size: CGSize, sizeKeys: [(Double, CGSize)] = [], corner: Double = 0, sides: Int = 5, inner: Double = 0.45,
           fill: LayerFill, stroke: LayerStroke = LayerStroke(), shadow: LayerShadow = LayerShadow()) -> ClipContent {
    var content = ShapeContent(kind, size: size, cornerRadius: corner, sides: sides, innerRadius: inner, fill: fill, stroke: stroke, shadow: shadow)
    content.size = keyed(size, sizeKeys)
    return .shape(content)
}

func color(exposure: Double = 0, contrast: Double = 1, saturation: Double = 1, temperature: Double = 6500, tint: Double = 0,
           exposureKeys: [(Double, Double)] = []) -> Effect {
    var correction = ColorCorrection()
    correction.exposure = keyed(exposure, exposureKeys, .linear)
    correction.contrast = Animatable(contrast)
    correction.saturation = Animatable(saturation)
    correction.temperature = Animatable(temperature)
    correction.tint = Animatable(tint)
    return Effect(id: nextID(), .colorCorrection(correction))
}

func mosaic(_ style: Mosaic.Style, scale: Double, mask: Mask) -> Effect {
    var parameters = Mosaic(style: style)
    parameters.scale = Animatable(scale)
    return Effect(id: nextID(), .mosaic(parameters), mask: mask)
}

func gain(_ decibels: Double) -> Effect {
    var parameters = Gain()
    parameters.decibels = Animatable(decibels)
    return Effect(id: nextID(), .gain(parameters))
}

func pan(_ position: Double, keys: [(Double, Double)] = []) -> Effect {
    var parameters = Pan()
    parameters.position = keyed(position, keys, .linear)
    return Effect(id: nextID(), .pan(parameters))
}

func reverb(_ room: Reverb.Room, mix: Double) -> Effect {
    var parameters = Reverb()
    parameters.room = room
    parameters.mix = Animatable(mix)
    return Effect(id: nextID(), .reverb(parameters))
}

func delay(time: Double, feedback: Double, mix: Double) -> Effect {
    var parameters = Delay()
    parameters.time = Animatable(time)
    parameters.feedback = Animatable(feedback)
    parameters.mix = Animatable(mix)
    return Effect(id: nextID(), .delay(parameters))
}

func equalizer(_ gains: [Double]) -> Effect {
    var parameters = Equalizer()
    for (index, value) in gains.enumerated() { parameters.bands[index].gain = Animatable(value) }
    return Effect(id: nextID(), .equalizer(parameters))
}

func track(_ key: String, _ kind: Track.Kind, _ name: String, _ clips: [Clip]) -> Track {
    Track(id: id("track/\(key)"), kind: kind, name: name, clips: clips)
}

func tracks(_ key: String, _ name: String, _ clips: [Clip]) -> [Track] {
    var rows: [[Clip]] = []
    for clip in clips.sorted(by: { $0.timelineStart < $1.timelineStart }) {
        if let row = rows.firstIndex(where: { $0.last!.timelineRange.end <= clip.timelineStart }) {
            rows[row].append(clip)
        } else {
            rows.append([clip])
        }
    }
    return rows.enumerated().map { index, row in
        track(index == 0 ? key : "\(key)-\(index + 1)", .video, index == 0 ? name : "\(name) \(index + 1)", row)
    }
}

// MARK: - The story

let chapters: [(start: Double, number: String, en: String, ja: String, colors: (UInt32, UInt32))] = [
    (21, "01", "Dawn", "夜明け", (0xFF8A5B, 0xFFC75F)),
    (70, "02", "Coast", "海辺", (0x2EC4B6, 0x4D96FF)),
    (123, "03", "The Journey", "旅路", (0xE76F51, 0xF4A261)),
    (165, "04", "Dusk", "夕暮れ", (0xC77DFF, 0xFF85A1)),
    (215, "05", "Night", "夜", (0x5E60CE, 0x48BFE3)),
]

var main: [Clip] = []
var cursor = 0.0
func scene(_ file: String, from: Double = 0.5, _ length: Double, speed: Double = 1, effects: [Effect] = [], opacity: Animatable<Double> = Animatable(1),
           kenBurns: (zoom: Double, drift: CGPoint)? = nil) {
    var clip = media(file, at: cursor, from: from, length: length, speed: speed, opacity: opacity, effects: effects)
    if let kenBurns { clip.applyKenBurns(zoom: kenBurns.zoom, drift: kenBurns.drift) }
    main.append(clip)
    cursor += length
}

scene("leader.mp4", from: 0, 5, effects: [color(contrast: 1.2, saturation: 0)])
scene("sunrise.mp4", 16, effects: [color(exposure: 0, saturation: 1.1, temperature: 5800, exposureKeys: [(0, -2.5), (2, 0)])])
scene("clouds.mp4", 12, effects: [color(contrast: 1.1, saturation: 1.05)])
scene("balloons.mp4", 13)
scene("lake.mp4", 13, effects: [color(saturation: 0.85, temperature: 7200)])
scene("turbines.mp4", 11)
scene("ocean.mp4", 15, effects: [color(saturation: 1.15)])
scene("sailboat.mp4", 13)
scene("underwater.mp4", 13, effects: [color(temperature: 7600, tint: -6)])
scene("ocean.mp4", from: 8, 12, speed: 0.5, kenBurns: (1.2, CGPoint(x: -0.04, y: 0.02)))
scene("train.mp4", 13)
scene("map.png", 9)
scene("desert.mp4", 13, effects: [color(contrast: 1.1, temperature: 5200)])
scene("train.mp4", from: 6.5, 7)
scene("blossoms.mp4", 13, effects: [color(exposure: 0.1, saturation: 1.1)])
scene("fireflies.mp4", 13, effects: [color(exposure: 0.15)])
scene("moonrise.mp4", 11)
scene("lighthouse.mp4", 13)
scene("city.mp4", 15, effects: [mosaic(.pixelate, scale: 0.012, mask: Mask(.rectangle, center: CGPoint(x: 0.3, y: 0.42),
                                                                           size: CGSize(width: 0.2, height: 0.16), feather: 0.004))])
scene("rain.mp4", 13, effects: [mosaic(.blur, scale: 0.02, mask: Mask(.ellipse, size: CGSize(width: 0.75, height: 0.8), feather: 0.12, isInverted: true))])
scene("neon.mp4", 13, effects: [color(saturation: 1.2)])
scene("hyperspace.mp4", 9)
scene("aurora.mp4", 15)
scene("fireworks.mp4", 15)
scene("aurora.mp4", from: 6, 19, speed: 0.5, effects: [color(exposure: -0.3, saturation: 0.9)])
scene("moonrise.mp4", 16, speed: 0.5, opacity: keyed(1, [(13, 1), (16, 0)], .linear))
let end = cursor

var transitions: [ClipTransition] = []
for (index, clip) in main.enumerated().dropFirst(2) {
    transitions.append(ClipTransition(id: id("transition/\(index)"), from: main[index - 1].id, to: clip.id, duration: s(1)))
}
transitions.insert(ClipTransition(id: id("transition/1"), from: main[0].id, to: main[1].id, duration: s(0.5)), at: 0)

let pictureInPicture = [
    media("postcard.png", at: 49, length: 8, opacity: fade(8), position: keyed(CGPoint(x: 0.76, y: 0.34), [(0, CGPoint(x: 0.8, y: 0.38)), (8, CGPoint(x: 0.74, y: 0.32))]),
          scale: keyed(0.34, [(0, 0.3), (1, 0.34)]), rotation: keyed(-4, [(0, -8), (8, -3)])),
    media("underwater.mp4", at: 88, from: 2, length: 8, opacity: fade(8, 0.8), position: Animatable(CGPoint(x: 0.22, y: 0.27)),
          scale: keyed(0.32, [(0, 0.2), (0.8, 0.32), (7.2, 0.32), (8, 0.2)])),
    media("ticket.png", at: 126, length: 8, opacity: fade(8),
          position: keyed(CGPoint(x: 0.73, y: 0.78), [(0, CGPoint(x: 1.25, y: 0.78)), (1.2, CGPoint(x: 0.73, y: 0.78)), (6.8, CGPoint(x: 0.73, y: 0.78)), (8, CGPoint(x: 1.25, y: 0.78))]),
          scale: Animatable(0.36), rotation: Animatable(3)),
    media("city.mp4", at: 233, from: 3, length: 8, opacity: fade(8, 0.6), position: Animatable(CGPoint(x: 0.78, y: 0.26)), scale: Animatable(0.3),
          effects: [color(saturation: 0.6), mosaic(.pixelate, scale: 0.012, mask: Mask(.rectangle, center: CGPoint(x: 0.3, y: 0.42), size: CGSize(width: 0.2, height: 0.16)))]),
    media("sunrise.mp4", at: 300, from: 9, length: 7, opacity: fade(7, 0.6), position: Animatable(CGPoint(x: 0.2, y: 0.25)), scale: Animatable(0.28),
          effects: [color(saturation: 1.2)]),
]

let overlays = [
    media("light-leaks.mp4", at: 5, from: 0, length: 9, opacity: fade(9, 1.5, to: 0.75), blend: .screen),
    media("light-leaks.mp4", at: 166, from: 0.5, length: 9, opacity: fade(9, 1.5, to: 0.45), blend: .add),
    media("bokeh.mp4", at: 180, from: 0.5, length: 9, opacity: fade(9, 1.5, to: 0.6), blend: .screen),
    media("snowfall.mp4", at: 266, from: 0, length: 12, opacity: fade(12, 1.5, to: 0.85), blend: .screen),
    media("snowfall.mp4", at: 296, from: 0.5, length: 11, opacity: fade(11, 2, to: 0.5), blend: .lighten),
    generated(shape(.rectangle, size: CGSize(width: 1920, height: 1080), fill: LayerFill(style: .radialGradient, color: RGBAColor(white: 0, alpha: 0.25),
                                                                                       endColor: RGBAColor(white: 0, alpha: 0.85))),
              at: 314, length: 16, opacity: keyed(1, [(0, 0), (1.5, 1)], .linear), blend: .multiply),
]

var graphics: [Clip] = []
graphics.append(generated(shape(.line, size: CGSize(width: 0, height: 0), sizeKeys: [(0, CGSize(width: 0, height: 0)), (1.2, CGSize(width: 760, height: 0))],
                                 fill: LayerFill(style: .none), stroke: LayerStroke(isEnabled: true, color: rgba(0xFFE0B8), width: 6)),
                          at: 8, length: 11, position: CGPoint(x: 0.5, y: 0.555)))
for chapter in chapters {
    graphics.append(generated(shape(.roundedRectangle, size: CGSize(width: 640, height: 118), corner: 59,
                                    fill: LayerFill(style: .linearGradient, color: rgba(chapter.colors.0, 0.92), endColor: rgba(chapter.colors.1, 0.92), angle: 0),
                                    shadow: LayerShadow(isEnabled: true, color: RGBAColor(white: 0, alpha: 0.35), blur: 24, offset: CGSize(width: 0, height: 8))),
                              at: chapter.start, length: 6, position: CGPoint(x: 0.21, y: 0.13),
                              positionKeys: [(0, CGPoint(x: -0.2, y: 0.13)), (0.7, CGPoint(x: 0.21, y: 0.13)), (5.3, CGPoint(x: 0.21, y: 0.13)), (6, CGPoint(x: -0.2, y: 0.13))]))
}
graphics.append(generated(shape(.roundedRectangle, size: CGSize(width: 420, height: 760), corner: 28, fill: LayerFill(style: .none),
                                stroke: LayerStroke(isEnabled: true, color: rgba(0xFFFFFF, 0.9), width: 6, dash: .dashed)),
                          at: 62, length: 6, position: CGPoint(x: 0.52, y: 0.42)))
graphics.append(generated(shape(.ellipse, size: CGSize(width: 560, height: 300), fill: LayerFill(style: .none),
                                stroke: LayerStroke(isEnabled: true, color: rgba(0xFFE066), width: 8, dash: .dotted)),
                          at: 100, length: 6, position: CGPoint(x: 0.33, y: 0.5), positionKeys: [(0, CGPoint(x: 0.22, y: 0.5)), (6, CGPoint(x: 0.42, y: 0.5))]))
graphics.append(generated(shape(.arrow, size: CGSize(width: 260, height: 110), fill: LayerFill(color: rgba(0xFFE066)),
                                shadow: LayerShadow(isEnabled: true)),
                          at: 101, length: 5, position: CGPoint(x: 0.62, y: 0.3), rotation: Animatable(150)))
for (index, pin) in [CGPoint(x: 0.172, y: 0.31), CGPoint(x: 0.396, y: 0.55), CGPoint(x: 0.599, y: 0.39), CGPoint(x: 0.792, y: 0.66)].enumerated() {
    let at = 137 + Double(index) * 1.6
    graphics.append(generated(shape(.ellipse, size: CGSize(width: 110, height: 110), fill: LayerFill(color: rgba(0xD62839, 0.18)),
                                    stroke: LayerStroke(isEnabled: true, color: rgba(0xD62839), width: 6)),
                              at: at, length: 145 - at, position: pin, scale: keyed(1, [(0, 0.2), (0.4, 1.2), (0.8, 1)])))
}
graphics.append(generated(shape(.rectangle, size: CGSize(width: 1920, height: 132), fill: LayerFill(color: .black)), at: 243, length: 13,
                          position: CGPoint(x: 0.5, y: 0.061), positionKeys: [(0, CGPoint(x: 0.5, y: -0.07)), (1, CGPoint(x: 0.5, y: 0.061))],
                          opacity: Animatable(1)))
for (index, spot) in [CGPoint(x: 0.24, y: 0.22), CGPoint(x: 0.7, y: 0.3), CGPoint(x: 0.5, y: 0.14)].enumerated() {
    let at = 283 + Double(index) * 2.5
    graphics.append(generated(shape(.star, size: CGSize(width: 120, height: 120), sides: 4 + index, inner: 0.35,
                                    fill: LayerFill(style: .radialGradient, color: .white, endColor: rgba(0xFFD166))),
                              at: at, length: 4, position: spot, scale: keyed(1, [(0, 0.1), (0.6, 1.1), (4, 0.4)]),
                              rotation: keyed(0, [(0, 0), (4, 90)], .linear)))
}
graphics.append(generated(shape(.polygon, size: CGSize(width: 300, height: 300), sides: 6, fill: LayerFill(style: .none),
                                stroke: LayerStroke(isEnabled: true, color: rgba(0x80FFDB), width: 5)),
                          at: 268, length: 6, position: CGPoint(x: 0.5, y: 0.35), rotation: keyed(0, [(0, 0), (6, 60)], .linear)))
graphics.append(media("badge.png", at: 314, length: 8, opacity: fade(8, 1), position: Animatable(CGPoint(x: 0.5, y: 0.42)),
                      scale: keyed(0.36, [(0, 0.3), (8, 0.38)], .linear)))

let letterboxBottom = generated(shape(.rectangle, size: CGSize(width: 1920, height: 132), fill: LayerFill(color: .black)), at: 243, length: 13,
                                position: CGPoint(x: 0.5, y: 0.939), positionKeys: [(0, CGPoint(x: 0.5, y: 1.07)), (1, CGPoint(x: 0.5, y: 0.939))],
                                opacity: Animatable(1))

var titles: [Clip] = []
titles.append(generated(text(plain("HORIZONS"), size: 210, weight: .heavy,
                             fill: LayerFill(style: .linearGradient, color: .white, endColor: rgba(0xFFC58A), angle: 90),
                             letterSpacing: keyed(30, [(0, 80), (11, 30)], .easeOut)),
                        at: 7, length: 12, position: CGPoint(x: 0.5, y: 0.45), opacity: fade(12, 1)))
for chapter in chapters {
    titles.append(generated(text([TextRun("\(chapter.number)  ", formatting: TextRun.Formatting(weight: .regular, color: rgba(0xFFFFFF, 0.75))),
                                  TextRun(t(chapter.en, chapter.ja))], size: 60, weight: .bold, shadow: false),
                            at: chapter.start, length: 6, position: CGPoint(x: 0.21, y: 0.13),
                            positionKeys: [(0, CGPoint(x: -0.2, y: 0.13)), (0.7, CGPoint(x: 0.21, y: 0.13)), (5.3, CGPoint(x: 0.21, y: 0.13)), (6, CGPoint(x: -0.2, y: 0.13))],
                            opacity: Animatable(1)))
}
let lowerThirds: [(Double, String, String)] = [
    (35, "Alpine Ridge · 5:42 AM", "アルプスの尾根・午前5時42分"), (76, "Sandy Bay · 6:10 PM", "サンディ湾・午後6時10分"),
    (147, "The Dune Sea · 1:25 PM", "砂の海・午後1時25分"), (192, "Hillside · 8:03 PM", "丘の上・午後8時3分"),
    (247, "Downtown · 11:48 PM", "ダウンタウン・午後11時48分"),
]
for (at, en, ja) in lowerThirds {
    titles.append(generated(text(plain(t(en, ja)), size: 46, weight: .semibold, alignment: .leading,
                                 background: TextBackground(isEnabled: true, color: RGBAColor(white: 0, alpha: 0.45), padding: 22, cornerRadius: 14)),
                            at: at, length: 5, position: CGPoint(x: 0.22, y: 0.84), opacity: fade(5, 0.4)))
}
for (index, (en, ja)) in [("Dawn Ridge", "夜明けの尾根"), ("Sandy Bay", "サンディ湾"), ("Dune Sea", "砂の海"), ("Neon City", "ネオンの街")].enumerated() {
    let pins = [CGPoint(x: 0.172, y: 0.42), CGPoint(x: 0.396, y: 0.66), CGPoint(x: 0.599, y: 0.5), CGPoint(x: 0.792, y: 0.77)]
    let at = 137.3 + Double(index) * 1.6
    titles.append(generated(text(plain(t(en, ja)), size: 34, weight: .bold, fill: LayerFill(color: rgba(0x264653)), shadow: false,
                                 background: TextBackground(isEnabled: true, color: rgba(0xFFFFFF, 0.9), padding: 12, cornerRadius: 10)),
                            at: at, length: 145 - at, position: pins[index], opacity: keyed(1, [(0, 0), (0.4, 1)], .linear)))
}
titles.append(generated(text(plain(t("Look closer", "よく見ると…")), size: 64, weight: .heavy, fill: LayerFill(color: rgba(0xFFE066)),
                             outline: LayerStroke(isEnabled: true, color: rgba(0x0B3C5D), width: 6)),
                        at: 101, length: 5, position: CGPoint(x: 0.76, y: 0.2), rotation: Animatable(-6), opacity: fade(5, 0.3)))
titles.append(generated(text(plain(t("Golden hour", "ゴールデンアワー")), size: 120, weight: .regular, font: serif, italic: !japanese,
                             fill: LayerFill(color: rgba(0xFFF1D6)), letterSpacing: keyed(4, [(0, 0), (8, 8)], .linear)),
                        at: 72, length: 8, position: CGPoint(x: 0.5, y: 0.3), opacity: fade(8, 1.2)))
titles.append(generated(text(plain(t("The grand finale", "グランドフィナーレ")), size: 110, weight: .black,
                             fill: LayerFill(style: .linearGradient, color: rgba(0xFF4D6D), endColor: rgba(0xFFD166), angle: 0),
                             outline: LayerStroke(isEnabled: true, color: .white, width: 4)),
                        at: 281, length: 6, position: CGPoint(x: 0.5, y: 0.5), scale: keyed(1, [(0, 0.6), (0.6, 1.05), (1, 1)]), opacity: fade(6, 0.4)))
titles.append(generated(text(plain(t("Made with Montage", "Montageで編集")), size: 56, weight: .semibold, letterSpacing: Animatable(2)),
                        at: 315, length: 7, position: CGPoint(x: 0.5, y: 0.78), opacity: fade(7, 1)))
let credits = t("""
HORIZONS

Scenes
Dawn · Coast · The Journey · Dusk · Night

Music
Morning Theme · On the Road · Night Drive

Narration
Samantha

Edited in Montage
""", """
HORIZONS

シーン
夜明け・海辺・旅路・夕暮れ・夜

音楽
朝のテーマ・旅の途中・ナイトドライブ

ナレーション
Samantha

Montageで編集
""")
titles.append(generated(text(plain(credits), size: 46, weight: .medium, lineSpacing: 14, wrap: 0.8),
                        at: 321, length: 9, position: CGPoint(x: 0.5, y: 1.4),
                        positionKeys: [(0, CGPoint(x: 0.5, y: 1.4)), (9, CGPoint(x: 0.5, y: 0.25))], opacity: Animatable(1)))
let subtitle = generated(text(plain(t("A day, from first light to starlight", "朝の光から、星空まで")), size: 54, weight: .medium, font: sans,
                              fill: LayerFill(color: rgba(0xFFF4E6))),
                         at: 9, length: 10, position: CGPoint(x: 0.5, y: 0.63), opacity: fade(10, 1.2))

let narration: [(Double, String, String)] = [
    (22.5, "Every day begins with a little light.", "一日は、小さな光から始まる。"),
    (72.5, "Out by the water, everything slows down.", "水辺では、すべてがゆっくり流れる。"),
    (125.5, "Then the road calls, and we keep moving.", "そして道が呼び、旅は続いていく。"),
    (167.5, "As the sun goes down, the world starts to glow.", "日が沈むと、世界が輝きはじめる。"),
    (217.5, "And when night falls, the sky puts on a show.", "夜になれば、空がショーを見せてくれる。"),
]
var captions = [subtitle]
for (at, en, ja) in narration {
    captions.append(generated(text(plain(t(en, ja)), size: 44, weight: .medium, shadow: false,
                                   background: TextBackground(isEnabled: true, color: RGBAColor(white: 0, alpha: 0.55), padding: 16, cornerRadius: 8)),
                              at: at - 0.3, length: 4, position: CGPoint(x: 0.5, y: 0.9), opacity: fade(4, 0.2)))
}

// MARK: - Sound

let voice = narration.enumerated().map { index, line in
    media("narration-\(index + 1).m4a", at: line.0, from: 0, length: items["narration-\(index + 1).m4a"]!.metadata.duration.seconds.rounded(.down),
          effects: index == 4 ? [reverb(.cathedral, mix: 0.25), gain(2)] : [reverb(.plate, mix: 0.1), equalizer([-4, 0, 2, 3])])
}

func ducked(_ start: Double, _ length: Double, level: Double = 0.9, fadeIn: Double = 2) -> Animatable<Double> {
    var keys: [(Double, Double)] = [(0, 0), (fadeIn, level)]
    for line in narration where line.0 > start + fadeIn + 0.5 && line.0 + 3.5 < start + length - 3 {
        let at = line.0 - start
        keys += [(at - 0.4, level), (at, level * 0.35), (at + 3.2, level * 0.35), (at + 3.8, level)]
    }
    keys += [(length - 3, level), (length, 0)]
    return keyed(level, keys, .linear)
}

let music = [
    media("music-dawn.m4a", at: 3, from: 0, length: 109, volume: ducked(3, 109, fadeIn: 4)),
    media("music-journey.m4a", at: 112, from: 0, length: 100, volume: ducked(112, 100), effects: [equalizer([-6, 0, 1, 2])]),
    media("music-night.m4a", at: 212, from: 0, length: 118, volume: ducked(212, 118), effects: [gain(-1)]),
]
let ambience = [
    media("birds.m4a", at: 21, from: 0, length: 26, volume: fade(26, 3, to: 0.7), effects: [pan(-0.6, keys: [(0, -0.6), (26, 0.6)])]),
    media("ocean.m4a", at: 70, from: 0, length: 40, volume: fade(40, 3, to: 0.8)),
    media("train.m4a", at: 123, from: 0, length: 22, volume: fade(22, 2, to: 0.6), effects: [equalizer([4, 0, -3, -6])]),
    media("crickets.m4a", at: 178, from: 0, length: 30, volume: fade(30, 3, to: 0.5), effects: [gain(-3)]),
    media("rain.m4a", at: 230, from: 0, length: 13, volume: fade(13, 2, to: 0.7)),
    media("fireworks.m4a", at: 280, from: 0, length: 15, volume: fade(15, 0.5, to: 0.9), effects: [reverb(.largeHall, mix: 0.2)]),
]
var effects: [Clip] = [
    media("chime.m4a", at: 7, from: 0, length: 3.5, effects: [delay(time: 0.3, feedback: 0.35, mix: 0.25)]),
    media("shutter.m4a", at: 49, from: 0, length: 0.5),
    media("whoosh.m4a", at: 254.5, from: 0, length: 2.5, effects: [pan(0, keys: [(0, -0.8), (2.5, 0.8)])]),
    media("chime.m4a", at: 314, from: 0, length: 3.5, volume: Animatable(0.8), effects: [reverb(.largeHall, mix: 0.3)]),
]
for chapter in chapters {
    effects.append(media("whoosh.m4a", at: chapter.start - 0.6, from: 0, length: 2.5, volume: Animatable(0.7)))
}

project.tracks = [
    track("main", .video, t("Story", "本編"), main),
    track("pip", .video, t("Picture in Picture", "ワイプ"), pictureInPicture),
    track("overlays", .video, t("Overlays", "オーバーレイ"), overlays),
] + tracks("graphics", t("Graphics", "図形"), graphics + [letterboxBottom])
  + tracks("titles", t("Titles", "タイトル"), titles) + [
    track("captions", .video, t("Captions", "字幕"), captions),
    track("narration", .audio, t("Narration", "ナレーション"), voice),
    track("music", .audio, t("Music", "音楽"), music),
    track("ambience", .audio, t("Ambience", "環境音"), ambience),
    track("effects", .audio, t("Sound Effects", "効果音"), effects),
]
project.transitions = transitions
project.markers = [
    (0, "Intro", "イントロ"), (21, "Dawn", "夜明け"), (70, "Coast", "海辺"), (123, "The Journey", "旅路"), (165, "Dusk", "夕暮れ"),
    (215, "Night", "夜"), (280, "Finale", "フィナーレ"), (314, "Credits", "クレジット"),
].map { Marker(id: id("marker/\($0.0)"), time: s($0.0), name: t($0.1, $0.2)) }

for track in project.tracks {
    for (a, b) in zip(track.clips, track.clips.dropFirst()) where a.timelineRange.end > b.timelineStart {
        fatalError("\(track.name ?? "?") overlaps at \(b.timelineStart.seconds)")
    }
}

// MARK: - Writing

let files = FileManager.default
if package != source {
    try? files.removeItem(at: package)
    try files.createDirectory(at: package.appendingPathComponent("Media"), withIntermediateDirectories: true)
    for item in project.media {
        guard case .package(let path) = item.location else { continue }
        try files.copyItem(at: source.appendingPathComponent(path), to: package.appendingPathComponent(path))
    }
}
try files.createDirectory(at: package.appendingPathComponent("Cache"), withIntermediateDirectories: true)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
try encoder.encode(project).write(to: package.appendingPathComponent("project.json"))
let layers = project.tracks.reduce(0) { $0 + $1.clips.count }
print("\(package.path): \(project.media.count) media, \(layers) clips, \(Int(end)) s")
