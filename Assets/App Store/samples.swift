#!/usr/bin/env swift
import AppKit
import AVFoundation

typealias Object = [String: Any]

let arguments = CommandLine.arguments
guard arguments.count == 3, ["en", "ja"].contains(arguments[1]) else { exit(2) }
let japanese = arguments[1] == "ja"
let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let sample = base.appending(path: "../Sample/Horizons.montage")
let destination = URL(fileURLWithPath: arguments[2])
guard destination.pathExtension == "montage", !FileManager.default.fileExists(atPath: destination.path) else {
    print("Choose a new .montage package")
    exit(2)
}
let media = destination.appending(path: "Media")
try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)

func t(_ en: String, _ ja: String) -> String { japanese ? ja : en }

let names = [
    "Scenes": t("Location shoots", "ロケ素材"), "Overlays": t("Overlays", "オーバーレイ"),
    "Stills": t("Club art", "部誌の挿絵"), "Story": t("Field trip", "校外撮影"),
    "Picture in Picture": t("Cutaways", "差し込み映像"), "Graphics": t("Graphics", "図形"),
    "Titles": t("Titles", "タイトル"), "Intro": t("Opening", "冒頭"), "Dawn": t("Dawn", "朝焼け"),
    "Coast": t("Coast", "海岸"), "The Journey": t("Abydos", "アビドス"),
    "Dusk": t("Bloom", "桜並木"), "Night": t("Night", "夜景"), "Finale": t("Fireworks", "花火"),
    "Credits": t("Credits", "制作"), "HORIZONS": t("SKY CLUB", "星空研究部"),
    "Alpine Ridge · 5:42 AM": t("East ridge · 5:42 AM", "東の尾根　午前5時42分"),
    "Sandy Bay · 6:10 PM": t("Club beach · 6:10 PM", "海の家　午後6時10分"),
    "Look closer": t("Beneath the waves", "波の下をのぞこう"),
    "Dawn Ridge": t("Hilltop", "丘の上"), "The Dune Sea · 1:25 PM": t("Sand trail · 1:25 PM", "砂丘の道　午後1時25分"),
    "Hillside · 8:03 PM": t("Campus · 8:03 PM", "学園　午後8時03分"),
    "Downtown · 11:48 PM": t("Millennium · 8:45 PM", "ミレニアム　午後8時45分"),
    "The grand finale": t("Festival lights", "合同祭の夜"), "Made with Montage": t("Sky Club Films", "星空研究部 制作"),
    "Golden hour": t("Last light", "夕暮れ"), "Sandy Bay": t("South shore", "南海岸"),
    "Dune Sea": t("Dunes", "砂丘"), "Neon City": t("Neon walk", "光の街"),
    "Countdown Leader": t("Opening slate", "撮影開始"), "Mountain Sunrise": t("Sunrise", "日の出"),
    "Cloud Timelapse": t("Morning clouds", "朝の雲"), "Hot-Air Balloons": t("Science fair", "科学祭"),
    "Misty Lake": t("Botany trip", "植物観察"), "Wind Farm": t("Engineering field", "風車の丘"),
    "Sunset Sea": t("Coast road", "海辺の道"), "Sailboat": t("Sailing club", "帆走部"),
    "Under the Waves": t("Tide pool", "潮だまり"), "Train Window": t("School train", "通学電車"),
    "Desert Caravan": t("Abydos field trip", "アビドス遠足"), "Cherry Blossoms": t("Club picnic", "お花見"),
    "Firefly Meadow": t("Fireflies", "蛍の里"), "Moonrise": t("Moonrise", "月の出"),
    "Lighthouse": t("Cape overlook", "灯台の岬"), "City Lights": t("Night market", "夜市"),
    "Rainy Window": t("After the rain", "雨上がり"), "Neon Grid": t("Game club", "ゲーム開発部"),
    "Warp Speed": t("Planetarium", "星空投影"), "Northern Lights": t("Aurora", "オーロラ"),
    "Fireworks": t("Festival night", "合同祭の花火"), "Light Leaks": t("Sun flare", "木漏れ日"),
    "Bokeh": t("Bokeh", "光の粒"), "Snowfall": t("First snow", "初雪"),
    "Route Map": t("Route", "経路図"), "Badge": t("Sky Club", "星空研究部"),
    "Postcard": t("Postcard", "絵はがき"), "Train Ticket": t("Field pass", "乗車券")
]

func localized(_ value: Any) -> Any {
    if let items = value as? [Any] { return items.map(localized) }
    guard let object = value as? Object else { return value }
    var result = object.mapValues(localized)
    for key in ["name", "text"] {
        guard let title = object[key] as? String else { continue }
        if title.hasPrefix("HORIZONS\n") {
            result[key] = t("SKY CLUB\n\nField trip diaries\n\nCamera   Hina\nEditing   Yuzu",
                            "星空研究部\n\n校外撮影日記\n\n撮影　ヒナ\n編集　ユズ")
        } else if let translated = names[title] {
            result[key] = translated
        } else if let stem = title.split(separator: " ").first, let name = names[String(stem)] {
            result[key] = name + title.dropFirst(stem.count)
        }
    }
    if japanese, object["fontFamily"] != nil { result["fontFamily"] = "Hiragino Sans" }
    return result
}

func card(_ name: String, size: [Int], at file: URL) throws {
    let width = size[0], height = size[1]
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let drawing = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = drawing
    defer { NSGraphicsContext.restoreGraphicsState() }
    let rect = NSRect(x: 0, y: 0, width: width, height: height)
    let paper = NSBezierPath(roundedRect: rect.insetBy(dx: 8, dy: 8), xRadius: 32, yRadius: 32)
    NSColor(srgbRed: 0.99, green: 0.95, blue: 0.86, alpha: 1).setFill()
    paper.fill()
    let dark = NSColor(srgbRed: 0.08, green: 0.21, blue: 0.36, alpha: 1)
    let coral = NSColor(srgbRed: 0.89, green: 0.32, blue: 0.21, alpha: 1)
    let small = rect.width * 0.048
    func line(_ value: String, _ point: CGPoint, _ size: Double, _ color: NSColor) {
        (value as NSString).draw(at: point, withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color
        ])
    }
    line(name == "ticket.png" ? t("ABYDOS EXPRESS", "アビドス急行") : t("SKY CLUB", "星空研究部"),
         CGPoint(x: small, y: rect.height * 0.68), small * 1.34, dark)
    let stations = [t("Campus", "学園前"), t("Oasis", "オアシス"), t("Abydos", "アビドス")]
    for (index, station) in stations.enumerated() {
        let x = rect.width * (0.15 + 0.33 * Double(index))
        let y = rect.height * 0.45
        if index != 2 {
            dark.setFill()
            NSBezierPath(rect: NSRect(x: x, y: y - 5, width: rect.width * 0.33, height: 10)).fill()
        }
        coral.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 24, y: y - 24, width: 48, height: 48)).fill()
        line(station, CGPoint(x: x - small * 1.6, y: rect.height * 0.18), small * 0.83, dark)
    }
    try rep.representation(using: .png, properties: [:])!.write(to: file, options: .atomic)
}

let data = try Data(contentsOf: sample.appending(path: "project.json"))
var project = try JSONSerialization.jsonObject(with: data) as! Object
let tracks = (project["tracks"] as! [Object]).filter { $0["kind"] as? String == "video" && $0["name"] as? String != "Captions" }
let items = (project["media"] as! [Object]).filter { ["video", "image"].contains($0["kind"] as? String ?? "") }
project["tracks"] = tracks
project["media"] = items
project["bins"] = (project["bins"] as! [Object]).filter { ["Scenes", "Overlays", "Stills"].contains($0["name"] as? String ?? "") }
let clipIDs = Set(tracks.flatMap { ($0["clips"] as! [Object]).compactMap { $0["id"] as? String } })
project["transitions"] = (project["transitions"] as! [Object]).filter {
    clipIDs.contains($0["incomingClipID"] as! String) && clipIDs.contains($0["outgoingClipID"] as! String)
}
for item in items {
    let path = (item["location"] as! [String: String])["package"]!
    guard path.range(of: #"^Media/[a-z-]+\.(mp4|png)$"#, options: .regularExpression) != nil else { exit(1) }
    let output = destination.appending(path: path)
    if path.hasSuffix(".mp4") {
        let input = sample.appending(path: path)
        let asset = AVURLAsset(url: input)
        let tracks = try await asset.load(.tracks)
        guard !tracks.isEmpty, tracks.allSatisfy({ $0.mediaType == .video }) else { exit(1) }
        try FileManager.default.copyItem(at: input, to: output)
    } else {
        let metadata = item["metadata"] as! Object
        try card(output.lastPathComponent, size: metadata["naturalSize"] as! [Int], at: output)
    }
}
guard !tracks.isEmpty, items.count > 10 else { exit(1) }
let result = try JSONSerialization.data(withJSONObject: localized(project), options: [.sortedKeys, .prettyPrinted])
try result.write(to: destination.appending(path: "project.json"), options: .atomic)
