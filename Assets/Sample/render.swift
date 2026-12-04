// Renders the showreel's media: drawn video scenes, stills, synthesized
// music, ambience and effects, and narration from `say`.
// Usage: swiftc -O render.swift -o /tmp/render && /tmp/render <Media folder> [file names...]

import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let W = 1920.0, H = 1080.0
let FPS = 30
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let requested = Set(CommandLine.arguments.dropFirst(2))
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func wanted(_ file: String) -> Bool { requested.isEmpty || requested.contains(file) }

// MARK: - Maths

struct RNG {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 &+ 1 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func d(_ a: Double = 0, _ b: Double = 1) -> Double {
        a + (b - a) * Double(next() >> 11) / Double(1 << 53)
    }
    mutating func i(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

func clamp(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double { min(max(x, a), b) }
func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = clamp((x - e0) / (e1 - e0))
    return t * t * (3 - 2 * t)
}

struct RGB {
    var r, g, b: Double
    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }
    init(r: Double, g: Double, b: Double) { (self.r, self.g, self.b) = (r, g, b) }
    func mix(_ o: RGB, _ t: Double) -> RGB { RGB(r: lerp(r, o.r, t), g: lerp(g, o.g, t), b: lerp(b, o.b, t)) }
    func cg(_ a: Double = 1) -> CGColor { CGColor(colorSpace: sRGB, components: [r, g, b, a])! }
}

func C(_ hex: UInt32, _ a: Double = 1) -> CGColor { RGB(hex).cg(a) }

struct Ridge {
    var waves: [(amp: Double, freq: Double, phase: Double)] = []
    init(_ rng: inout RNG, amp: Double, freq: Double, octaves: Int = 4) {
        var a = amp, f = freq
        for _ in 0..<octaves {
            waves.append((a, f, rng.d(0, 2 * .pi)))
            a *= 0.45
            f *= 2.1
        }
    }
    func y(_ x: Double) -> Double { waves.reduce(0) { $0 + $1.amp * sin(x * $1.freq + $1.phase) } }
}

// MARK: - Drawing

extension CGContext {
    func fillVertical(_ rect: CGRect, _ colors: [CGColor], _ locations: [CGFloat]? = nil) {
        saveGState()
        clip(to: rect)
        let gradient = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: locations)!
        drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.minX, y: rect.maxY), options: [])
        restoreGState()
    }

    func fillLinear(_ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint, _ locations: [CGFloat]? = nil) {
        saveGState()
        addPath(path)
        clip()
        let gradient = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: locations)!
        drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }

    func glow(_ center: CGPoint, _ radius: Double, _ color: RGB, _ alpha: Double, inner: Double = 0) {
        let gradient = CGGradient(colorsSpace: sRGB, colors: [color.cg(alpha), color.cg(alpha * 0.35), color.cg(0)] as CFArray,
                                  locations: [0, 0.35, 1])!
        drawRadialGradient(gradient, startCenter: center, startRadius: inner, endCenter: center, endRadius: radius, options: [])
    }

    func disc(_ center: CGPoint, _ radius: Double, _ color: CGColor) {
        setFillColor(color)
        fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    func fillRidge(_ y: (Double) -> Double, color: CGColor, bottom: Double = H, x0: Double = -20, x1: Double = W + 20, step: Double = 8) {
        setFillColor(color)
        addPath(ridgePath(y, bottom: bottom, x0: x0, x1: x1, step: step))
        fillPath()
    }

    func text(_ string: String, at point: CGPoint, size: Double, weight: Double = 0.4, color: CGColor, center: Bool = true,
              font name: String = "Helvetica Neue", kern: Double = 0) {
        let traits = [kCTFontWeightTrait: weight] as CFDictionary
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name, kCTFontTraitsAttribute: traits] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        let attributed = NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTKernAttributeName as String): kern,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        saveGState()
        translateBy(x: point.x - (center ? width / 2 : 0), y: point.y)
        scaleBy(x: 1, y: -1)
        textPosition = .zero
        CTLineDraw(line, self)
        restoreGState()
    }
}

func ridgePath(_ y: (Double) -> Double, bottom: Double = H, x0: Double = -20, x1: Double = W + 20, step: Double = 8) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: x0, y: bottom))
    var x = x0
    while x <= x1 {
        path.addLine(to: CGPoint(x: x, y: y(x)))
        x += step
    }
    path.addLine(to: CGPoint(x: x1, y: y(x1)))
    path.addLine(to: CGPoint(x: x1, y: bottom))
    path.closeSubpath()
    return path
}

struct Clouds {
    struct Cloud { var x, y, scale, speed: Double; var puffs: [(dx: Double, dy: Double, r: Double, phase: Double)] }
    var clouds: [Cloud] = []
    var shade: RGB
    init(_ rng: inout RNG, count: Int, yRange: ClosedRange<Double>, scale: ClosedRange<Double>, speed: ClosedRange<Double>,
         shade: RGB = RGB(0xC9D6E6)) {
        self.shade = shade
        for _ in 0..<count {
            var puffs: [(Double, Double, Double, Double)] = []
            for _ in 0..<14 {
                let dx = rng.d(-1, 1)
                puffs.append((dx * 170, rng.d(-40, 10) * (1 - abs(dx) * 0.5), rng.d(45, 95) * (1 - abs(dx) * 0.4), rng.d(0, 6.3)))
            }
            clouds.append(Cloud(x: rng.d(-200, W + 200), y: rng.d(yRange.lowerBound, yRange.upperBound),
                                scale: rng.d(scale.lowerBound, scale.upperBound), speed: rng.d(speed.lowerBound, speed.upperBound),
                                puffs: puffs))
        }
    }

    func draw(_ ctx: CGContext, _ t: Double, alpha: Double = 1, tint: RGB = RGB(0xFFFFFF)) {
        for cloud in clouds {
            let span = W + 800
            let x = (cloud.x + cloud.speed * t + 400).truncatingRemainder(dividingBy: span) - 400
            for pass in 0..<2 {
                for puff in cloud.puffs {
                    let r = puff.r * cloud.scale * (1 + 0.08 * sin(t * 0.7 + puff.phase))
                    let center = CGPoint(x: x + puff.dx * cloud.scale, y: cloud.y + puff.dy * cloud.scale + (pass == 0 ? r * 0.25 : 0))
                    let color = pass == 0 ? shade : tint
                    let gradient = CGGradient(colorsSpace: sRGB, colors: [color.cg(alpha * 0.95), color.cg(alpha * 0.8), color.cg(0)] as CFArray,
                                              locations: [0, 0.55, 1])!
                    ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: r, options: [])
                }
            }
        }
    }
}

func stars(_ ctx: CGContext, _ seed: UInt64, count: Int, maxY: Double, t: Double, alpha: Double = 1) {
    var rng = RNG(seed)
    for _ in 0..<count {
        let x = rng.d(0, W), y = rng.d(0, maxY), r = rng.d(0.6, 2.2), phase = rng.d(0, 6.3), speed = rng.d(0.5, 3)
        let twinkle = 0.55 + 0.45 * sin(t * speed + phase)
        ctx.disc(CGPoint(x: x, y: y), r, C(0xFFFFFF, alpha * twinkle * clamp(1.2 - y / maxY)))
    }
}

func pine(_ ctx: CGContext, x: Double, base: Double, height: Double, color: CGColor) {
    let path = CGMutablePath()
    let width = height * 0.42
    let tiers = 4
    for tier in 0..<tiers {
        let f = Double(tier) / Double(tiers)
        let top = base - height * (0.35 + 0.65 * (1 - f) ) - height * 0.0
        let bottom = base - height * f * 0.75
        let w = width * (1 - f * 0.55)
        path.move(to: CGPoint(x: x, y: top))
        path.addLine(to: CGPoint(x: x + w / 2, y: bottom))
        path.addLine(to: CGPoint(x: x - w / 2, y: bottom))
        path.closeSubpath()
    }
    path.addRect(CGRect(x: x - height * 0.03, y: base - height * 0.12, width: height * 0.06, height: height * 0.12))
    ctx.setFillColor(color)
    ctx.addPath(path)
    ctx.fillPath()
}

// MARK: - Scenes

struct Scene {
    let file: String
    let seconds: Double
    let draw: (CGContext, Double) -> Void
}

var scenes: [Scene] = []

scenes.append(Scene(file: "leader.mp4", seconds: 6) { ctx, t in
    ctx.setFillColor(C(0x2B2A28))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    let center = CGPoint(x: W / 2, y: H / 2)
    guard t < 5 else {
        ctx.setFillColor(C(0x000000))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        return
    }
    let second = floor(t), fraction = t - second
    ctx.glow(center, 700, RGB(0x8A8578), 0.5)
    ctx.setFillColor(C(0x77736A, 0.8))
    ctx.move(to: center)
    ctx.addArc(center: center, radius: 900, startAngle: -.pi / 2, endAngle: -.pi / 2 + fraction * 2 * .pi, clockwise: false)
    ctx.closePath()
    ctx.fillPath()
    ctx.setStrokeColor(C(0xEDE8DC, 0.85))
    ctx.setLineWidth(6)
    for radius in [300.0, 380] {
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
    ctx.setLineWidth(3)
    ctx.strokeLineSegments(between: [CGPoint(x: 0, y: center.y), CGPoint(x: W, y: center.y), CGPoint(x: center.x, y: 0), CGPoint(x: center.x, y: H)])
    ctx.text("\(5 - Int(second))", at: CGPoint(x: center.x, y: center.y + 170), size: 480, weight: 0.3, color: C(0xF4EFE3))
    var rng = RNG(UInt64(t * 30) + 7)
    for _ in 0..<rng.i(4) {
        let x = rng.d(0, W)
        ctx.setStrokeColor(C(0xFFFFFF, rng.d(0.1, 0.35)))
        ctx.setLineWidth(rng.d(1, 3))
        ctx.strokeLineSegments(between: [CGPoint(x: x, y: rng.d(0, H / 2)), CGPoint(x: x + rng.d(-10, 10), y: rng.d(H / 2, H))])
    }
    for _ in 0..<12 {
        ctx.disc(CGPoint(x: rng.d(0, W), y: rng.d(0, H)), rng.d(1, 4), C(0x000000, rng.d(0.2, 0.6)))
    }
})

do {
    var rng = RNG(2)
    let ridges = (0..<4).map { i in Ridge(&rng, amp: 70 - Double(i) * 8, freq: 0.0025 + Double(i) * 0.0012) }
    let birds = (0..<9).map { _ in (x: rng.d(-600, 200), y: rng.d(180, 420), s: rng.d(0.6, 1.2), phase: rng.d(0, 6.3)) }
    let seconds = 18.0
    scenes.append(Scene(file: "sunrise.mp4", seconds: seconds) { ctx, t in
        let p = t / seconds
        let top = RGB(0x1B1F4A).mix(RGB(0x4F86CF), smooth(0, 1, p))
        let middle = RGB(0xB0507A).mix(RGB(0xF3A86A), smooth(0, 1, p))
        let horizon = RGB(0xFFC387).mix(RGB(0xFFF0D2), smooth(0, 1, p))
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [top.cg(), middle.cg(), horizon.cg()], [0, 0.45, 0.72])
        let sun = CGPoint(x: W * 0.62, y: lerp(H * 0.78, H * 0.38, smooth(0, 1, p)))
        ctx.glow(sun, 900, RGB(0xFFB45E), 0.55)
        ctx.glow(sun, 240, RGB(0xFFF1D0), 0.9)
        ctx.disc(sun, 68, C(0xFFF6E2))
        for bird in birds {
            let x = bird.x + t * 70 * bird.s, y = bird.y + sin(t * 0.8 + bird.phase) * 12
            let flap = sin(t * 9 * bird.s + bird.phase) * 10 * bird.s
            ctx.setStrokeColor(C(0x2A2238, 0.85))
            ctx.setLineWidth(3 * bird.s)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: x - 18 * bird.s, y: y - flap))
            ctx.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - 9 * bird.s, y: y - 8 * bird.s))
            ctx.addQuadCurve(to: CGPoint(x: x + 18 * bird.s, y: y - flap), control: CGPoint(x: x + 9 * bird.s, y: y - 8 * bird.s))
            ctx.strokePath()
        }
        let colors: [RGB] = [RGB(0x8E7BAE), RGB(0x6A5A8E), RGB(0x47385F), RGB(0x241B33)]
        for (i, ridge) in ridges.enumerated() {
            let base = H * (0.6 + Double(i) * 0.1)
            let drift = t * Double(i + 1) * 6
            let color = colors[i].mix(horizon, (0.35 - Double(i) * 0.1) * (0.5 + p * 0.5))
            ctx.fillRidge({ base + ridge.y($0 + drift) }, color: color.cg())
            ctx.fillVertical(CGRect(x: 0, y: base - 40, width: W, height: 160), [horizon.cg(0), horizon.cg(0.16 - Double(i) * 0.03), horizon.cg(0)])
        }
    })
}

do {
    var rng = RNG(3)
    let clouds = Clouds(&rng, count: 11, yRange: 120...820, scale: 0.8...1.9, speed: 60...150)
    scenes.append(Scene(file: "clouds.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x2F74D0), C(0x6FAAE8), C(0xB9DCF6)], [0, 0.55, 1])
        ctx.glow(CGPoint(x: W * 0.16, y: H * 0.12), 700, RGB(0xFFF7DF), 0.6)
        clouds.draw(ctx, t)
    })
}

do {
    var rng = RNG(4)
    let hills = (0..<2).map { i in Ridge(&rng, amp: 40, freq: 0.003 + Double(i) * 0.002) }
    let palette: [(UInt32, UInt32)] = [(0xE5484D, 0xFFD166), (0x2A9D8F, 0xF4F1DE), (0xF77F00, 0x003049), (0x8338EC, 0xFFBE0B),
                                       (0x06D6A0, 0x118AB2), (0xEF476F, 0xFFFFFF), (0xFB8500, 0x219EBC)]
    let balloons = (0..<7).map { i in
        (x: rng.d(150, W - 150), y: rng.d(H * 0.5, H * 1.05), size: rng.d(0.45, 1.25), rise: rng.d(14, 32), phase: rng.d(0, 6.3),
         colors: palette[i])
    }.sorted { $0.size < $1.size }
    let sky = RGB(0xFFE2C4)
    scenes.append(Scene(file: "balloons.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x86BDF5), C(0xC9DDF2), sky.cg()], [0, 0.55, 1])
        ctx.glow(CGPoint(x: W * 0.8, y: H * 0.78), 800, RGB(0xFFD9A8), 0.5)
        ctx.fillRidge({ H * 0.8 + hills[0].y($0 + t * 3) }, color: RGB(0x9FB7A6).mix(sky, 0.3).cg())
        for balloon in balloons {
            let s = balloon.size
            let x = balloon.x + sin(t * 0.4 + balloon.phase) * 20
            let y = balloon.y - balloon.rise * t * s
            let fade = (1 - s) * 0.35
            ctx.saveGState()
            ctx.translateBy(x: x, y: y)
            ctx.rotate(by: sin(t * 0.6 + balloon.phase) * 0.03)
            ctx.scaleBy(x: s, y: s)
            let envelope = CGMutablePath()
            envelope.move(to: CGPoint(x: 0, y: 70))
            envelope.addCurve(to: CGPoint(x: -110, y: -120), control1: CGPoint(x: -60, y: 30), control2: CGPoint(x: -120, y: -30))
            envelope.addCurve(to: CGPoint(x: 110, y: -120), control1: CGPoint(x: -100, y: -260), control2: CGPoint(x: 100, y: -260))
            envelope.addCurve(to: CGPoint(x: 0, y: 70), control1: CGPoint(x: 120, y: -30), control2: CGPoint(x: 60, y: 30))
            ctx.addPath(envelope)
            ctx.saveGState()
            ctx.clip()
            let a = RGB(balloon.colors.0).mix(sky, fade), b = RGB(balloon.colors.1).mix(sky, fade)
            ctx.setFillColor(a.cg())
            ctx.fill(CGRect(x: -130, y: -260, width: 260, height: 340))
            for (i, width) in [170.0, 110, 50].enumerated() {
                ctx.setFillColor((i % 2 == 0 ? b : a).cg())
                ctx.fillEllipse(in: CGRect(x: -width / 2, y: -300, width: width, height: 420))
            }
            ctx.fillVertical(CGRect(x: -130, y: -260, width: 260, height: 340), [C(0xFFFFFF, 0.25), C(0x000000, 0), C(0x000000, 0.25)])
            ctx.restoreGState()
            ctx.setStrokeColor(C(0x4A3B2A, 0.8))
            ctx.setLineWidth(2)
            ctx.strokeLineSegments(between: [CGPoint(x: -22, y: 60), CGPoint(x: -14, y: 100), CGPoint(x: 22, y: 60), CGPoint(x: 14, y: 100)])
            ctx.setFillColor(RGB(0x7A5532).mix(sky, fade).cg())
            ctx.fill(CGRect(x: -16, y: 100, width: 32, height: 26))
            ctx.restoreGState()
        }
        ctx.fillRidge({ H * 0.9 + hills[1].y($0 + t * 8) }, color: RGB(0x5E8A63).cg())
    })
}

do {
    var rng = RNG(5)
    let hill = Ridge(&rng, amp: 50, freq: 0.004)
    let trees = (0..<70).map { _ in (x: rng.d(-40, W + 40), h: rng.d(60, 170)) }.sorted { $0.h < $1.h }
    let mist = (0..<6).map { _ in (x: rng.d(0, W), y: rng.d(H * 0.4, H * 0.62), w: rng.d(600, 1300), speed: rng.d(8, 25)) }
    let horizon = H * 0.56
    scenes.append(Scene(file: "lake.mp4", seconds: 14) { ctx, t in
        let drawLand = { (ctx: CGContext) in
            ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: horizon), [C(0xC8D5E3), C(0xEDE6DA), C(0xF8E5CB)])
            ctx.glow(CGPoint(x: W * 0.3, y: horizon - 120), 500, RGB(0xFFF4E0), 0.7)
            ctx.fillRidge({ horizon - 110 + hill.y($0) }, color: C(0xAAB8C4), bottom: horizon)
            for tree in trees {
                pine(ctx, x: tree.x, base: horizon, height: tree.h, color: RGB(0x3D4E4B).mix(RGB(0xAAB8C4), 0.6 - tree.h / 170 * 0.6).cg())
            }
        }
        drawLand(ctx)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: horizon, width: W, height: H - horizon))
        ctx.translateBy(x: 0, y: horizon * 2)
        ctx.scaleBy(x: 1, y: -1)
        drawLand(ctx)
        ctx.restoreGState()
        ctx.fillVertical(CGRect(x: 0, y: horizon, width: W, height: H - horizon), [C(0x9FB3C2, 0.35), C(0x4F6C80, 0.75)])
        var rng = RNG(55)
        for row in 0..<60 {
            let y = horizon + pow(Double(row) / 60, 1.6) * (H - horizon)
            let x = rng.d(-200, W) + sin(t * 0.8 + Double(row)) * 40
            ctx.setStrokeColor(C(0xFFFFFF, 0.08 + 0.1 * Double(row) / 60))
            ctx.setLineWidth(1 + Double(row) / 30)
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: y), CGPoint(x: x + rng.d(120, 600), y: y)])
        }
        let swan = CGPoint(x: W * 0.15 + t * 45, y: horizon + 150)
        ctx.setStrokeColor(C(0xFFFFFF, 0.35))
        ctx.setLineWidth(2)
        for k in 1...4 {
            let d = Double(k) * 60
            ctx.strokeLineSegments(between: [CGPoint(x: swan.x - 20, y: swan.y + 18), CGPoint(x: swan.x - 20 - d, y: swan.y + 18 + d * 0.18),
                                             CGPoint(x: swan.x - 20, y: swan.y + 18), CGPoint(x: swan.x - 20 - d, y: swan.y + 18 - d * 0.02)])
        }
        ctx.setFillColor(C(0xFBFBF7))
        ctx.fillEllipse(in: CGRect(x: swan.x - 45, y: swan.y - 8, width: 90, height: 32))
        ctx.setStrokeColor(C(0xFBFBF7))
        ctx.setLineWidth(9)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: swan.x + 30, y: swan.y))
        ctx.addQuadCurve(to: CGPoint(x: swan.x + 38, y: swan.y - 58), control: CGPoint(x: swan.x + 52, y: swan.y - 20))
        ctx.strokePath()
        ctx.disc(CGPoint(x: swan.x + 44, y: swan.y - 58), 4, C(0xE07A2F))
        for band in mist {
            let x = (band.x + t * band.speed).truncatingRemainder(dividingBy: W + band.w) - band.w / 2
            let rect = CGRect(x: x - band.w / 2, y: band.y - 50, width: band.w, height: 100)
            let gradient = CGGradient(colorsSpace: sRGB, colors: [C(0xFFFFFF, 0.35), C(0xFFFFFF, 0)] as CFArray, locations: nil)!
            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.scaleBy(x: band.w / 100, y: 1)
            ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 50, options: [])
            ctx.restoreGState()
        }
    })
}

do {
    let horizon = H * 0.54
    scenes.append(Scene(file: "ocean.mp4", seconds: 16) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: horizon), [C(0x2C2D5E), C(0x8E4F7E), C(0xE8705A), C(0xFFC178)], [0, 0.4, 0.75, 1])
        let sun = CGPoint(x: W * 0.5, y: horizon - 30 + t * 4)
        ctx.glow(sun, 800, RGB(0xFF9A5A), 0.6)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: horizon))
        ctx.disc(sun, 95, C(0xFFE3B0))
        ctx.restoreGState()
        var rng = RNG(66)
        for _ in 0..<7 {
            let y = rng.d(H * 0.08, horizon * 0.8), w = rng.d(300, 800), x = (rng.d(0, W) + t * rng.d(4, 12)).truncatingRemainder(dividingBy: W + w) - w / 2
            ctx.setFillColor(C(0xF6A38A, 0.35))
            ctx.fillEllipse(in: CGRect(x: x - w / 2, y: y, width: w, height: rng.d(8, 22)))
        }
        ctx.fillVertical(CGRect(x: 0, y: horizon, width: W, height: H - horizon), [C(0x6E4A78), C(0x2C2450), C(0x120F2A)])
        for row in 0..<46 {
            let f = Double(row) / 46
            let y = horizon + pow(f, 1.8) * (H - horizon) + 2
            let amp = 1 + f * 16, freq = 0.02 / (0.3 + f)
            let path = CGMutablePath()
            var x = -10.0
            path.move(to: CGPoint(x: x, y: y))
            while x < W + 10 {
                path.addLine(to: CGPoint(x: x, y: y + sin(x * freq + t * (1.2 + f) + Double(row) * 1.7) * amp))
                x += 12
            }
            ctx.addPath(path)
            ctx.setStrokeColor(C(0xFFB98A, 0.08 + 0.12 * (1 - f)))
            ctx.setLineWidth(1 + f * 5)
            ctx.strokePath()
        }
        var glitter = RNG(UInt64(t * 15) + 100)
        for _ in 0..<160 {
            let f = glitter.d(0, 1)
            let y = horizon + pow(f, 1.6) * (H - horizon)
            let spread = 60 + f * 420
            let x = W * 0.5 + glitter.d(-1, 1) * spread * glitter.d(0.2, 1)
            ctx.setFillColor(C(0xFFE0A8, glitter.d(0.3, 0.9) * (1 - f * 0.6)))
            ctx.fill(CGRect(x: x, y: y, width: glitter.d(8, 40) * (0.4 + f), height: 1.5 + f * 3))
        }
    })
}

do {
    var rng = RNG(7)
    let seabed = Ridge(&rng, amp: 30, freq: 0.004)
    let weeds = (0..<26).map { _ in (x: rng.d(0, W), h: rng.d(120, 360), phase: rng.d(0, 6.3)) }
    let bubbles = (0..<60).map { _ in (x: rng.d(0, W), r: rng.d(3, 14), speed: rng.d(40, 120), phase: rng.d(0, 6.3), offset: rng.d(0, H)) }
    let schools = (0..<3).map { k in (y: rng.d(H * 0.3, H * 0.7), speed: rng.d(60, 120) * (k == 1 ? -1 : 1), color: [0xFFB703, 0xFB8500, 0xFFE066][k],
                                      fish: (0..<18).map { _ in (dx: rng.d(-180, 180), dy: rng.d(-70, 70), s: rng.d(0.7, 1.2)) }) }
    scenes.append(Scene(file: "underwater.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x2BB5D8), C(0x0F6E9C), C(0x05304F)], [0, 0.5, 1])
        for k in 0..<8 {
            let x = W * (Double(k) + 0.5) / 8 + sin(t * 0.3 + Double(k)) * 60
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x - 30, y: -10))
            path.addLine(to: CGPoint(x: x + 30, y: -10))
            path.addLine(to: CGPoint(x: x + 260 + sin(t * 0.5 + Double(k)) * 80, y: H))
            path.addLine(to: CGPoint(x: x + 60, y: H))
            path.closeSubpath()
            ctx.fillLinear(path, [C(0xFFFFFF, 0.16 + 0.06 * sin(t + Double(k))), C(0xFFFFFF, 0)], from: CGPoint(x: x, y: 0), to: CGPoint(x: x, y: H * 0.9))
        }
        for row in 0..<8 {
            let y = 10 + Double(row) * 14
            let path = CGMutablePath()
            var x = -10.0
            path.move(to: CGPoint(x: x, y: y))
            while x < W + 10 {
                path.addLine(to: CGPoint(x: x, y: y + sin(x * 0.012 + t * 1.5 + Double(row)) * 8 + sin(x * 0.031 - t) * 4))
                x += 14
            }
            ctx.addPath(path)
            ctx.setStrokeColor(C(0xD8F6FF, 0.25 - Double(row) * 0.025))
            ctx.setLineWidth(3)
            ctx.strokePath()
        }
        for school in schools {
            let cx = (school.speed > 0 ? -300 : W + 300) + school.speed * t
            for fish in school.fish {
                let x = cx + fish.dx + sin(t * 2 + fish.dy) * 8, y = school.y + fish.dy + sin(t * 1.3 + fish.dx) * 10
                let dir = school.speed > 0 ? 1.0 : -1.0, s = fish.s
                ctx.setFillColor(C(UInt32(school.color), 0.9))
                ctx.fillEllipse(in: CGRect(x: x - 20 * s, y: y - 8 * s, width: 40 * s, height: 16 * s))
                ctx.move(to: CGPoint(x: x - dir * 16 * s, y: y))
                ctx.addLine(to: CGPoint(x: x - dir * 32 * s, y: y - 10 * s))
                ctx.addLine(to: CGPoint(x: x - dir * 32 * s, y: y + 10 * s))
                ctx.fillPath()
            }
        }
        ctx.fillRidge({ H * 0.88 + seabed.y($0) }, color: C(0x8C7A4E))
        ctx.fillVertical(CGRect(x: 0, y: H * 0.82, width: W, height: H * 0.18), [C(0x0F6E9C, 0.5), C(0x05304F, 0.6)])
        ctx.setLineCap(.round)
        for weed in weeds {
            let base = CGPoint(x: weed.x, y: H * 0.9 + seabed.y(weed.x))
            let sway = sin(t * 0.9 + weed.phase) * 40
            ctx.setStrokeColor(C(0x2E8B57, 0.85))
            ctx.setLineWidth(10)
            ctx.move(to: base)
            ctx.addCurve(to: CGPoint(x: base.x + sway, y: base.y - weed.h), control1: CGPoint(x: base.x - 30, y: base.y - weed.h * 0.4),
                         control2: CGPoint(x: base.x + sway * 1.5 + 30, y: base.y - weed.h * 0.7))
            ctx.strokePath()
        }
        for bubble in bubbles {
            let y = (H + 40) - (bubble.offset + bubble.speed * t).truncatingRemainder(dividingBy: H + 80)
            let x = bubble.x + sin(t * 2 + bubble.phase) * 10
            ctx.setStrokeColor(C(0xE6FBFF, 0.6))
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: x - bubble.r, y: y - bubble.r, width: bubble.r * 2, height: bubble.r * 2))
            ctx.disc(CGPoint(x: x - bubble.r * 0.35, y: y - bubble.r * 0.35), bubble.r * 0.25, C(0xFFFFFF, 0.7))
        }
    })
}

do {
    var rng = RNG(8)
    let clouds = Clouds(&rng, count: 6, yRange: 80...300, scale: 0.6...1.1, speed: 10...25)
    let island = Ridge(&rng, amp: 40, freq: 0.006, octaves: 3)
    let horizon = H * 0.58
    scenes.append(Scene(file: "sailboat.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: horizon), [C(0x3A93F0), C(0x9FD0FA), C(0xE2F3FF)])
        clouds.draw(ctx, t)
        ctx.fillRidge({ x in x > W * 0.55 && x < W * 0.95 ? horizon - 50 * sin((x - W * 0.55) / (W * 0.4) * .pi) + island.y(x) * 0.6 : horizon },
                      color: C(0x5F8F7A), bottom: horizon + 1)
        ctx.fillVertical(CGRect(x: 0, y: horizon, width: W, height: H - horizon), [C(0x4D9BD6), C(0x1E6FB3), C(0x0B3C6B)])
        var waves = RNG(88)
        for row in 0..<40 {
            let f = Double(row) / 40
            let y = horizon + pow(f, 1.7) * (H - horizon)
            for _ in 0..<12 {
                let w = waves.d(20, 90) * (0.3 + f * 2), x = (waves.d(0, W) + t * 30 * (0.5 + f)).truncatingRemainder(dividingBy: W + 200) - 100
                ctx.setFillColor(C(0xFFFFFF, 0.12 + 0.25 * f * (0.5 + 0.5 * sin(t * 2 + x))))
                ctx.fill(CGRect(x: x, y: y + sin(t + x) * 2, width: w, height: 1.5 + f * 3))
            }
        }
        let boat = CGPoint(x: W * 0.12 + t * 60, y: horizon + 150 + sin(t * 1.4) * 4)
        ctx.saveGState()
        ctx.translateBy(x: boat.x, y: boat.y)
        ctx.rotate(by: sin(t * 1.1) * 0.03)
        ctx.setStrokeColor(C(0xFFFFFF, 0.5))
        ctx.setLineWidth(3)
        for k in 1...5 {
            let d = Double(k) * 50
            ctx.strokeLineSegments(between: [CGPoint(x: -110 - d, y: 8 + Double(k) * 4), CGPoint(x: -80 - d * 1.4, y: 8 + Double(k) * 4)])
        }
        ctx.setFillColor(C(0x0E1B3A))
        ctx.move(to: CGPoint(x: -130, y: -20))
        ctx.addLine(to: CGPoint(x: 140, y: -20))
        ctx.addLine(to: CGPoint(x: 100, y: 14))
        ctx.addLine(to: CGPoint(x: -100, y: 14))
        ctx.fillPath()
        ctx.setFillColor(C(0xC8102E))
        ctx.fill(CGRect(x: -122, y: -24, width: 256, height: 6))
        ctx.setFillColor(C(0x3B2F2A))
        ctx.fill(CGRect(x: -4, y: -330, width: 8, height: 312))
        ctx.setFillColor(C(0xFDFDF8))
        ctx.move(to: CGPoint(x: 8, y: -320))
        ctx.addQuadCurve(to: CGPoint(x: 150, y: -40), control: CGPoint(x: 120, y: -200))
        ctx.addLine(to: CGPoint(x: 8, y: -40))
        ctx.fillPath()
        ctx.setFillColor(C(0xF2EFE6))
        ctx.move(to: CGPoint(x: -8, y: -290))
        ctx.addLine(to: CGPoint(x: -8, y: -40))
        ctx.addQuadCurve(to: CGPoint(x: -120, y: -40), control: CGPoint(x: -70, y: -120))
        ctx.fillPath()
        ctx.restoreGState()
        for k in 0..<3 {
            let x = W * 0.3 + Double(k) * 220 + t * 35, y = 260 + Double(k) * 50 + sin(t + Double(k)) * 20
            let flap = sin(t * 6 + Double(k)) * 8
            ctx.setStrokeColor(C(0x2A2A2A, 0.8))
            ctx.setLineWidth(3)
            ctx.move(to: CGPoint(x: x - 20, y: y - flap))
            ctx.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - 10, y: y - 10))
            ctx.addQuadCurve(to: CGPoint(x: x + 20, y: y - flap), control: CGPoint(x: x + 10, y: y - 10))
            ctx.strokePath()
        }
    })
}

do {
    var rng = RNG(9)
    let far = Ridge(&rng, amp: 80, freq: 0.002)
    let mid = Ridge(&rng, amp: 40, freq: 0.004)
    let trees = (0..<40).map { _ in (x: rng.d(0, 4000), r: rng.d(40, 90), h: rng.d(60, 140)) }
    let clouds = Clouds(&rng, count: 5, yRange: 120...300, scale: 0.6...1.0, speed: -30 ... -15)
    scenes.append(Scene(file: "train.mp4", seconds: 14) { ctx, t in
        let rock = sin(t * 7) * 2 + sin(t * 13) * 1
        ctx.saveGState()
        ctx.translateBy(x: 0, y: rock)
        ctx.fillVertical(CGRect(x: 0, y: -10, width: W, height: H), [C(0x6CB6EE), C(0xCFE9FB)])
        clouds.draw(ctx, t)
        ctx.fillRidge({ H * 0.52 + far.y($0 + t * 25) }, color: C(0x7D93B5))
        ctx.fillRidge({ H * 0.66 + mid.y($0 + t * 120) }, color: C(0x7DB36A))
        ctx.fillVertical(CGRect(x: 0, y: H * 0.72, width: W, height: H * 0.3), [C(0x8DC26F), C(0x5D9A4C)])
        for tree in trees {
            let x = (tree.x - t * 520).truncatingRemainder(dividingBy: 4000) + (tree.x - t * 520 < 0 ? 4000 : 0) - 200
            guard x > -200, x < W + 200 else { continue }
            let base = H * 0.8
            ctx.setFillColor(C(0x5A3E2B))
            ctx.fill(CGRect(x: x - 8, y: base - tree.h, width: 16, height: tree.h))
            ctx.disc(CGPoint(x: x, y: base - tree.h), tree.r, C(0x2F6B3A))
            ctx.disc(CGPoint(x: x - tree.r * 0.3, y: base - tree.h - tree.r * 0.3), tree.r * 0.6, C(0x3F8A4A))
        }
        let spacing = 900.0
        let offset = (t * 1400).truncatingRemainder(dividingBy: spacing)
        var x = -offset
        ctx.setStrokeColor(C(0x2A2A2A, 0.8))
        while x < W + spacing {
            ctx.setFillColor(C(0x3B2E26))
            ctx.fill(CGRect(x: x, y: H * 0.18, width: 22, height: H * 0.9))
            ctx.setLineWidth(3)
            for k in 0..<2 {
                ctx.move(to: CGPoint(x: x + 11, y: H * 0.22 + Double(k) * 30))
                ctx.addQuadCurve(to: CGPoint(x: x + spacing + 11, y: H * 0.22 + Double(k) * 30), control: CGPoint(x: x + spacing / 2, y: H * 0.34 + Double(k) * 30))
                ctx.strokePath()
            }
            x += spacing
        }
        ctx.restoreGState()
        let window = CGRect(x: 150, y: 110, width: W - 300, height: H - 260)
        let frame = CGMutablePath()
        frame.addRect(CGRect(x: 0, y: 0, width: W, height: H))
        frame.addPath(CGPath(roundedRect: window, cornerWidth: 90, cornerHeight: 90, transform: nil))
        ctx.addPath(frame)
        ctx.setFillColor(C(0x2B2F36))
        ctx.fillPath(using: .evenOdd)
        ctx.fillVertical(CGRect(x: 0, y: H - 150, width: W, height: 150), [C(0x3A3F48), C(0x1B1E23)])
        ctx.setStrokeColor(C(0x6F7682))
        ctx.setLineWidth(14)
        ctx.addPath(CGPath(roundedRect: window, cornerWidth: 90, cornerHeight: 90, transform: nil))
        ctx.strokePath()
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: window, cornerWidth: 90, cornerHeight: 90, transform: nil))
        ctx.clip()
        let streak = CGMutablePath()
        streak.move(to: CGPoint(x: 500, y: 110))
        streak.addLine(to: CGPoint(x: 700, y: 110))
        streak.addLine(to: CGPoint(x: 300, y: H))
        streak.addLine(to: CGPoint(x: 100, y: H))
        ctx.addPath(streak)
        ctx.setFillColor(C(0xFFFFFF, 0.07))
        ctx.fillPath()
        ctx.restoreGState()
    })
}

do {
    var rng = RNG(10)
    let dunes = (0..<4).map { i in Ridge(&rng, amp: 60 - Double(i) * 6, freq: 0.0018 + Double(i) * 0.0007, octaves: 2) }
    let grains = (0..<140).map { _ in (x: rng.d(0, W), y: rng.d(H * 0.8, H), s: rng.d(60, 200)) }
    scenes.append(Scene(file: "desert.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x2F7FCB), C(0x8FC2E8), C(0xF6D7A7)], [0, 0.45, 0.7])
        ctx.glow(CGPoint(x: W * 0.78, y: H * 0.18), 600, RGB(0xFFF5D6), 0.8)
        ctx.disc(CGPoint(x: W * 0.78, y: H * 0.18), 55, C(0xFFFBEB))
        let colors: [(UInt32, UInt32)] = [(0xEBC08A, 0xD9A46E), (0xE3A15E, 0xC27B3E), (0xD98C45, 0xA5582A), (0xCB7A36, 0x8F4520)]
        for (i, dune) in dunes.enumerated() {
            let base = H * (0.55 + Double(i) * 0.11)
            let drift = t * Double(i + 1) * 10
            let path = ridgePath({ base + dune.y($0 + drift) })
            ctx.fillLinear(path, [C(colors[i].0), C(colors[i].1)], from: CGPoint(x: 0, y: base - 80), to: CGPoint(x: W * 0.4, y: base + 200))
            if i == 1 {
                for k in 0..<5 {
                    let x = W * 0.12 + Double(k) * 70 + t * 22
                    let y = base + dune.y(x + drift) - 2
                    let step = sin(t * 4 + Double(k)) * 6
                    ctx.setFillColor(C(0x4A2A16))
                    ctx.fillEllipse(in: CGRect(x: x - 22, y: y - 46, width: 44, height: 20))
                    ctx.fillEllipse(in: CGRect(x: x - 10, y: y - 58, width: 20, height: 18))
                    ctx.fill(CGRect(x: x + 14, y: y - 66, width: 6, height: 26))
                    ctx.fillEllipse(in: CGRect(x: x + 14, y: y - 70, width: 16, height: 9))
                    ctx.setStrokeColor(C(0x4A2A16))
                    ctx.setLineWidth(3)
                    ctx.strokeLineSegments(between: [CGPoint(x: x - 14, y: y - 30), CGPoint(x: x - 14 + step, y: y),
                                                     CGPoint(x: x + 12, y: y - 30), CGPoint(x: x + 12 - step, y: y)])
                }
            }
        }
        for grain in grains {
            let x = (grain.x - t * grain.s).truncatingRemainder(dividingBy: W)
            ctx.setFillColor(C(0xFFE3B5, 0.4))
            ctx.fill(CGRect(x: x < 0 ? x + W : x, y: grain.y, width: 6, height: 1.5))
        }
    })
}

do {
    var rng = RNG(11)
    let hills = (0..<3).map { i in Ridge(&rng, amp: 50, freq: 0.002 + Double(i) * 0.001, octaves: 2) }
    let clouds = Clouds(&rng, count: 6, yRange: 100...320, scale: 0.7...1.3, speed: 20...40)
    let turbines = [(x: 0.15, base: 0.62, s: 0.55, phase: 0.3), (x: 0.32, base: 0.6, s: 0.45, phase: 1.1), (x: 0.52, base: 0.7, s: 0.8, phase: 2.0),
                    (x: 0.74, base: 0.66, s: 0.6, phase: 0.7), (x: 0.9, base: 0.78, s: 1.0, phase: 2.6)]
    scenes.append(Scene(file: "turbines.mp4", seconds: 12) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x5CA9F5), C(0xBFE2FB), C(0xE8F6FF)], [0, 0.6, 1])
        clouds.draw(ctx, t)
        let colors: [UInt32] = [0x9CC98A, 0x6FB25F, 0x4E9446]
        for (i, hill) in hills.enumerated() {
            ctx.fillRidge({ H * (0.62 + Double(i) * 0.1) + hill.y($0) }, color: C(colors[i]))
            for turbine in turbines where (turbine.s < 0.6 ? 0 : turbine.s < 0.9 ? 1 : 2) == i {
                let x = W * turbine.x, base = H * turbine.base + 20, s = turbine.s, height = 520 * s
                let hub = CGPoint(x: x, y: base - height)
                ctx.setFillColor(C(0xF4F6F8))
                ctx.move(to: CGPoint(x: x - 10 * s, y: base))
                ctx.addLine(to: CGPoint(x: x + 10 * s, y: base))
                ctx.addLine(to: CGPoint(x: x + 4 * s, y: hub.y))
                ctx.addLine(to: CGPoint(x: x - 4 * s, y: hub.y))
                ctx.fillPath()
                for blade in 0..<3 {
                    let angle = t * 1.6 + turbine.phase + Double(blade) * 2 * .pi / 3
                    ctx.saveGState()
                    ctx.translateBy(x: hub.x, y: hub.y)
                    ctx.rotate(by: angle)
                    ctx.setFillColor(C(0xFFFFFF))
                    ctx.move(to: CGPoint(x: 0, y: -6 * s))
                    ctx.addQuadCurve(to: CGPoint(x: 240 * s, y: 0), control: CGPoint(x: 80 * s, y: -16 * s))
                    ctx.addLine(to: CGPoint(x: 0, y: 6 * s))
                    ctx.fillPath()
                    ctx.restoreGState()
                }
                ctx.disc(hub, 9 * s, C(0xDDE3EA))
            }
        }
    })
}

do {
    var rng = RNG(12)
    let treeline = Ridge(&rng, amp: 30, freq: 0.006)
    let blades = (0..<520).map { _ in (x: rng.d(-20, W + 20), h: rng.d(60, 260), lean: rng.d(-30, 30), phase: rng.d(0, 6.3)) }
    let flies = (0..<80).map { _ in (x: rng.d(0, W), y: rng.d(H * 0.35, H * 0.95), a: rng.d(30, 120), f: rng.d(0.1, 0.4), phase: rng.d(0, 6.3), blink: rng.d(0.8, 2.2)) }
    scenes.append(Scene(file: "fireflies.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x151440), C(0x4B2F6E), C(0xC97A6A), C(0xF2B27A)], [0, 0.4, 0.62, 0.72])
        stars(ctx, 120, count: 80, maxY: H * 0.4, t: t)
        ctx.fillRidge({ H * 0.66 + treeline.y($0) - abs(sin($0 * 0.05)) * 30 }, color: C(0x1E1534))
        ctx.fillVertical(CGRect(x: 0, y: H * 0.7, width: W, height: H * 0.3), [C(0x1E1534), C(0x0B0A1A)])
        ctx.setLineCap(.round)
        for blade in blades {
            let base = H + 10
            let sway = sin(t * 1.2 + blade.phase + blade.x * 0.004) * 14
            ctx.setStrokeColor(C(0x0E0C20))
            ctx.setLineWidth(4)
            ctx.move(to: CGPoint(x: blade.x, y: base))
            ctx.addQuadCurve(to: CGPoint(x: blade.x + blade.lean + sway, y: base - blade.h), control: CGPoint(x: blade.x, y: base - blade.h * 0.6))
            ctx.strokePath()
        }
        for fly in flies {
            let x = fly.x + sin(t * fly.f * 2 + fly.phase) * fly.a
            let y = fly.y + cos(t * fly.f * 1.6 + fly.phase * 1.3) * fly.a * 0.5
            let on = pow(max(0, sin(t * fly.blink + fly.phase)), 3)
            ctx.glow(CGPoint(x: x, y: y), 36, RGB(0xE8FF7A), 0.7 * on)
            ctx.disc(CGPoint(x: x, y: y), 3.5, C(0xFAFFD0, 0.3 + 0.7 * on))
        }
    })
}

do {
    var rng = RNG(13)
    let blobs = (0..<26).map { _ in (x: rng.d(0, W), y: rng.d(0, H), r: rng.d(80, 220)) }
    let petals = (0..<140).map { _ in (x: rng.d(-200, W), y: rng.d(-H, H), s: rng.d(0.5, 1.4), spin: rng.d(1, 4), phase: rng.d(0, 6.3)) }
    let branches: [(start: CGPoint, c1: CGPoint, c2: CGPoint, end: CGPoint, width: Double)] = [
        (CGPoint(x: -40, y: 140), CGPoint(x: 380, y: 120), CGPoint(x: 600, y: 300), CGPoint(x: 1000, y: 260), 34),
        (CGPoint(x: 420, y: 160), CGPoint(x: 520, y: 40), CGPoint(x: 700, y: 30), CGPoint(x: 860, y: -20), 18),
        (CGPoint(x: W + 40, y: 520), CGPoint(x: 1600, y: 480), CGPoint(x: 1450, y: 360), CGPoint(x: 1240, y: 330), 28),
        (CGPoint(x: 1560, y: 470), CGPoint(x: 1560, y: 620), CGPoint(x: 1420, y: 700), CGPoint(x: 1330, y: 760), 14),
    ]
    func point(_ b: (start: CGPoint, c1: CGPoint, c2: CGPoint, end: CGPoint, width: Double), _ u: Double) -> CGPoint {
        let v = 1 - u
        let x = v * v * v * b.start.x + 3 * v * v * u * b.c1.x + 3 * v * u * u * b.c2.x + u * u * u * b.end.x
        let y = v * v * v * b.start.y + 3 * v * v * u * b.c1.y + 3 * v * u * u * b.c2.y + u * u * u * b.end.y
        return CGPoint(x: x, y: y)
    }
    var flowers: [(CGPoint, Double, Double)] = []
    for branch in branches {
        for _ in 0..<70 {
            let p = point(branch, rng.d(0.15, 1))
            flowers.append((CGPoint(x: p.x + rng.d(-70, 70), y: p.y + rng.d(-60, 60)), rng.d(12, 24), rng.d(0, 1)))
        }
    }
    func blossom(_ ctx: CGContext, _ c: CGPoint, _ r: Double, _ shade: Double) {
        let color = RGB(0xFFC6D9).mix(RGB(0xF48FB1), shade)
        for k in 0..<5 {
            let a = Double(k) * 2 * .pi / 5
            ctx.disc(CGPoint(x: c.x + cos(a) * r * 0.55, y: c.y + sin(a) * r * 0.55), r * 0.55, color.cg(0.95))
        }
        ctx.disc(c, r * 0.25, C(0xD94F7A))
    }
    scenes.append(Scene(file: "blossoms.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0xA9D8FF), C(0xDDEFFF), C(0xFFE8F0)])
        for blob in blobs {
            ctx.glow(CGPoint(x: blob.x + sin(t * 0.2 + blob.r) * 20, y: blob.y), blob.r, RGB(0xFFD1E0), 0.5)
        }
        let sway = sin(t * 0.7) * 4
        ctx.saveGState()
        ctx.translateBy(x: 0, y: sway)
        ctx.setLineCap(.round)
        for branch in branches {
            ctx.setStrokeColor(C(0x4B2E2A))
            ctx.setLineWidth(branch.width)
            ctx.move(to: branch.start)
            ctx.addCurve(to: branch.end, control1: branch.c1, control2: branch.c2)
            ctx.strokePath()
        }
        for flower in flowers {
            blossom(ctx, flower.0, flower.1, flower.2)
        }
        ctx.restoreGState()
        for petal in petals {
            let y = (petal.y + t * 70 * petal.s + H).truncatingRemainder(dividingBy: H * 2) - H * 0.5
            let x = petal.x + t * 45 * petal.s + sin(t * 1.3 + petal.phase) * 40
            ctx.saveGState()
            ctx.translateBy(x: x.truncatingRemainder(dividingBy: W + 200), y: y)
            ctx.rotate(by: t * petal.spin + petal.phase)
            ctx.scaleBy(x: 1, y: 0.4 + 0.6 * abs(sin(t * petal.spin * 0.7 + petal.phase)))
            ctx.setFillColor(C(0xFFB7CE, 0.9))
            ctx.fillEllipse(in: CGRect(x: -10 * petal.s, y: -6 * petal.s, width: 20 * petal.s, height: 12 * petal.s))
            ctx.restoreGState()
        }
    })
}

do {
    var rng = RNG(14)
    let cliff = Ridge(&rng, amp: 20, freq: 0.01, octaves: 3)
    let horizon = H * 0.62
    scenes.append(Scene(file: "lighthouse.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: horizon), [C(0x050A1F), C(0x14244D), C(0x2E4A7A)])
        stars(ctx, 140, count: 220, maxY: horizon, t: t)
        ctx.disc(CGPoint(x: W * 0.18, y: H * 0.18), 46, C(0xF5F1DF))
        ctx.disc(CGPoint(x: W * 0.18 + 18, y: H * 0.18 - 10), 42, C(0x07102B))
        ctx.fillVertical(CGRect(x: 0, y: horizon, width: W, height: H - horizon), [C(0x14284F), C(0x060D22)])
        for row in 0..<30 {
            let f = Double(row) / 30, y = horizon + pow(f, 1.7) * (H - horizon)
            let path = CGMutablePath()
            var x = -10.0
            path.move(to: CGPoint(x: x, y: y))
            while x < W + 10 {
                path.addLine(to: CGPoint(x: x, y: y + sin(x * 0.01 / (0.3 + f) + t * 1.2 + Double(row)) * (1 + f * 10)))
                x += 14
            }
            ctx.addPath(path)
            ctx.setStrokeColor(C(0x7FA4D9, 0.12))
            ctx.setLineWidth(1 + f * 3)
            ctx.strokePath()
        }
        let lamp = CGPoint(x: W * 0.72, y: H * 0.26)
        let angle = t * 1.1
        let reach = 2400.0, spread = 0.09 + 0.06 * abs(sin(angle))
        let direction = cos(angle)
        let path = CGMutablePath()
        path.move(to: lamp)
        let aim = direction >= 0 ? 0.0 : .pi
        let tilt = 0.05 * sin(angle * 2)
        path.addLine(to: CGPoint(x: lamp.x + cos(aim + tilt - spread) * reach, y: lamp.y + sin(aim + tilt - spread) * reach * 0.25 + 40))
        path.addLine(to: CGPoint(x: lamp.x + cos(aim + tilt + spread) * reach, y: lamp.y + sin(aim + tilt + spread) * reach * 0.25 + 160))
        path.closeSubpath()
        let strength = 0.25 + 0.35 * abs(direction)
        ctx.fillLinear(path, [C(0xFFF1B8, strength), C(0xFFF1B8, 0)], from: lamp,
                       to: CGPoint(x: lamp.x + (direction >= 0 ? 1 : -1) * reach * 0.8, y: lamp.y))
        ctx.fillRidge({ x in x < W * 0.55 ? H * 2 : H * 0.5 + (W - x) * 0.05 + cliff.y(x) + max(0, W * 0.62 - x) * 2 }, color: C(0x0A0F1C))
        let base = H * 0.5 + cliff.y(lamp.x) + (W - lamp.x) * 0.05
        let tower = CGMutablePath()
        tower.move(to: CGPoint(x: lamp.x - 40, y: base))
        tower.addLine(to: CGPoint(x: lamp.x + 40, y: base))
        tower.addLine(to: CGPoint(x: lamp.x + 24, y: lamp.y + 30))
        tower.addLine(to: CGPoint(x: lamp.x - 24, y: lamp.y + 30))
        tower.closeSubpath()
        ctx.addPath(tower)
        ctx.saveGState()
        ctx.clip()
        ctx.setFillColor(C(0xD9D9DE))
        ctx.fill(CGRect(x: lamp.x - 50, y: lamp.y, width: 100, height: base - lamp.y))
        ctx.setFillColor(C(0xB3263A))
        var y = lamp.y + 60
        while y < base {
            ctx.fill(CGRect(x: lamp.x - 50, y: y, width: 100, height: 40))
            y += 80
        }
        ctx.restoreGState()
        ctx.setFillColor(C(0x111827, 0.45))
        ctx.fill(CGRect(x: lamp.x, y: lamp.y + 30, width: 40, height: base - lamp.y - 30))
        ctx.glow(lamp, 160, RGB(0xFFF1B8), 0.9)
        ctx.setFillColor(C(0x1F2937))
        ctx.fill(CGRect(x: lamp.x - 30, y: lamp.y - 50, width: 60, height: 14))
        ctx.move(to: CGPoint(x: lamp.x - 30, y: lamp.y - 50))
        ctx.addLine(to: CGPoint(x: lamp.x, y: lamp.y - 80))
        ctx.addLine(to: CGPoint(x: lamp.x + 30, y: lamp.y - 50))
        ctx.fillPath()
        ctx.disc(lamp, 16, C(0xFFFBE6))
    })
}

do {
    var rng = RNG(15)
    struct Building { var x, w, h: Double; var lit: [Bool]; var seed: UInt64 }
    func buildings(_ count: Int, height: ClosedRange<Double>) -> [Building] {
        var x = -40.0
        var list: [Building] = []
        while x < W + 40 {
            let w = rng.d(80, 200), h = rng.d(height.lowerBound, height.upperBound)
            list.append(Building(x: x, w: w, h: h, lit: (0..<400).map { _ in rng.d() < 0.45 }, seed: rng.next()))
            x += w + rng.d(4, 20)
        }
        return list
    }
    let back = buildings(0, height: 300...620)
    let front = buildings(0, height: 200...480)
    let ground = H * 0.84
    scenes.append(Scene(file: "city.mp4", seconds: 16) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: ground), [C(0x090D2A), C(0x2E2560), C(0x8B4A7A)], [0, 0.6, 1])
        stars(ctx, 150, count: 60, maxY: H * 0.35, t: t)
        ctx.glow(CGPoint(x: W * 0.82, y: H * 0.16), 220, RGB(0xFFF2D1), 0.35)
        ctx.disc(CGPoint(x: W * 0.82, y: H * 0.16), 52, C(0xFFF6E0))
        for (layer, list) in [back, front].enumerated() {
            for b in list {
                let top = ground - b.h - (layer == 0 ? 140 : 0)
                ctx.setFillColor(layer == 0 ? C(0x1C1D40) : C(0x0D0E22))
                ctx.fill(CGRect(x: b.x, y: top, width: b.w, height: ground - top))
                var index = 0
                var flicker = RNG(b.seed &+ UInt64(t / 2.5))
                var y = top + 18
                while y < ground - 20 {
                    var x = b.x + 12
                    while x < b.x + b.w - 18 {
                        let on = b.lit[index % b.lit.count] != (flicker.d() < 0.04)
                        if on {
                            ctx.setFillColor(layer == 0 ? C(0xC9A86A, 0.55) : C(0xFFD27A, 0.9))
                            ctx.fill(CGRect(x: x, y: y, width: 12, height: 16))
                        }
                        index += 1
                        x += 24
                    }
                    y += 30
                }
            }
        }
        let board = CGRect(x: W * 0.3 - 170, y: H * 0.42 - 70, width: 340, height: 140)
        ctx.setFillColor(C(0x0D0E22))
        ctx.fill(CGRect(x: board.midX - 8, y: board.maxY, width: 16, height: ground - board.maxY))
        ctx.setFillColor(C(0xFF3D7F))
        ctx.fill(board)
        ctx.glow(CGPoint(x: board.midX, y: board.midY), 320, RGB(0xFF3D7F), 0.35)
        ctx.setFillColor(C(0xFFF0F6))
        ctx.fill(board.insetBy(dx: 10, dy: 10))
        ctx.text("CALL NOW", at: CGPoint(x: board.midX, y: board.minY + 58), size: 40, weight: 0.6, color: C(0xD81B60))
        ctx.text("555-0199", at: CGPoint(x: board.midX, y: board.minY + 112), size: 52, weight: 0.7, color: C(0x1A1A2E))
        ctx.fillVertical(CGRect(x: 0, y: ground, width: W, height: H - ground), [C(0x15152B), C(0x07070F)])
        ctx.setFillColor(C(0x2A2A40))
        ctx.fill(CGRect(x: 0, y: ground + 30, width: W, height: 8))
        var cars = RNG(77)
        for _ in 0..<26 {
            let lane = cars.i(2), speed = cars.d(300, 520) * (lane == 0 ? 1 : -1)
            let x = (cars.d(0, W + 600) + t * speed).truncatingRemainder(dividingBy: W + 600)
            let px = x < 0 ? x + W + 600 - 300 : x - 300
            let y = ground + 70 + Double(lane) * 50
            let color = lane == 0 ? RGB(0xFF3B30) : RGB(0xFFF4D6)
            let trail = CGRect(x: lane == 0 ? px - 260 : px, y: y - 4, width: 260, height: 8)
            ctx.fillLinear(CGPath(rect: trail, transform: nil), [color.cg(lane == 0 ? 0 : 0.9), color.cg(lane == 0 ? 0.9 : 0)],
                           from: CGPoint(x: trail.minX, y: y), to: CGPoint(x: trail.maxX, y: y))
        }
    })
}

do {
    var rng = RNG(16)
    let colors: [UInt32] = [0xFFB347, 0xFF5E5B, 0x4ECDC4, 0xFFF1D6, 0xC779D0, 0xFFD166]
    let bokeh = (0..<70).map { _ in (x: rng.d(0, W), y: rng.d(H * 0.2, H), r: rng.d(30, 110), c: colors[rng.i(colors.count)], phase: rng.d(0, 6.3)) }
    let drops = (0..<220).map { _ in (x: rng.d(0, W), y: rng.d(0, H), r: rng.d(3, 12), slide: rng.d() < 0.18 ? rng.d(40, 160) : 0, start: rng.d(0, 14)) }
    scenes.append(Scene(file: "rain.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x06080F), C(0x141A2B)])
        for b in bokeh {
            let breathe = 0.75 + 0.25 * sin(t * 0.8 + b.phase)
            let center = CGPoint(x: b.x + sin(t * 0.15 + b.phase) * 30, y: b.y)
            ctx.disc(center, b.r, C(b.c, 0.22 * breathe))
            ctx.setStrokeColor(C(b.c, 0.3 * breathe))
            ctx.setLineWidth(3)
            ctx.strokeEllipse(in: CGRect(x: center.x - b.r, y: center.y - b.r, width: b.r * 2, height: b.r * 2))
        }
        var streaks = RNG(UInt64(t * 30) + 500)
        for _ in 0..<50 {
            let x = streaks.d(0, W), y = streaks.d(0, H), l = streaks.d(30, 90)
            ctx.setStrokeColor(C(0xBFD4FF, 0.12))
            ctx.setLineWidth(1.5)
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: y), CGPoint(x: x - l * 0.2, y: y + l)])
        }
        for drop in drops {
            var y = drop.y
            if drop.slide > 0, t > drop.start {
                let moved = (t - drop.start) * drop.slide
                y = (drop.y + moved).truncatingRemainder(dividingBy: H + 40)
                ctx.setStrokeColor(C(0xDDE8FF, 0.12))
                ctx.setLineWidth(drop.r * 0.5)
                ctx.strokeLineSegments(between: [CGPoint(x: drop.x, y: max(0, y - min(moved, 300))), CGPoint(x: drop.x, y: y)])
            }
            ctx.disc(CGPoint(x: drop.x, y: y), drop.r, C(0x9FB4D9, 0.28))
            ctx.setStrokeColor(C(0xE8F0FF, 0.35))
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: drop.x - drop.r, y: y - drop.r, width: drop.r * 2, height: drop.r * 2))
            ctx.disc(CGPoint(x: drop.x - drop.r * 0.3, y: y - drop.r * 0.35), drop.r * 0.25, C(0xFFFFFF, 0.6))
        }
    })
}

do {
    var rng = RNG(17)
    let range = Ridge(&rng, amp: 90, freq: 0.005, octaves: 3)
    let horizon = H * 0.6
    scenes.append(Scene(file: "neon.mp4", seconds: 14) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: horizon), [C(0x0D0221), C(0x3A0F6B), C(0xB0247F), C(0xFF6B6B)], [0, 0.45, 0.85, 1])
        stars(ctx, 170, count: 120, maxY: H * 0.4, t: t)
        let sun = CGPoint(x: W / 2, y: horizon - 60)
        ctx.glow(sun, 600, RGB(0xFF5FA2), 0.45)
        ctx.saveGState()
        let clip = CGMutablePath()
        clip.addRect(CGRect(x: 0, y: 0, width: W, height: sun.y - 60))
        for k in 0..<7 {
            let y = sun.y - 60 + Double(k) * 30 + (t * 12).truncatingRemainder(dividingBy: 30)
            clip.addRect(CGRect(x: 0, y: y, width: W, height: 30 - Double(k) * 3.4))
        }
        ctx.addPath(clip)
        ctx.clip()
        ctx.fillLinear(CGPath(ellipseIn: CGRect(x: sun.x - 280, y: sun.y - 280, width: 560, height: 560), transform: nil),
                       [C(0xFFE45E), C(0xFF7A59), C(0xFF2A6D)], from: CGPoint(x: sun.x, y: sun.y - 280), to: CGPoint(x: sun.x, y: sun.y + 200))
        ctx.restoreGState()
        let mountains = ridgePath({ horizon - 40 - abs(range.y($0)) * 1.4 }, bottom: horizon)
        ctx.addPath(mountains)
        ctx.setFillColor(C(0x1A0636))
        ctx.fillPath()
        ctx.addPath(mountains)
        ctx.setStrokeColor(C(0xFF2A6D, 0.9))
        ctx.setLineWidth(3)
        ctx.strokePath()
        ctx.fillVertical(CGRect(x: 0, y: horizon, width: W, height: H - horizon), [C(0x1A0636), C(0x07010F)])
        let vanish = CGPoint(x: W / 2, y: horizon)
        for pass in 0..<2 {
            ctx.setStrokeColor(pass == 0 ? C(0xFF2A6D, 0.25) : C(0xFF6EC7, 0.95))
            ctx.setLineWidth(pass == 0 ? 9 : 2.5)
            for k in -18...18 {
                ctx.strokeLineSegments(between: [vanish, CGPoint(x: vanish.x + Double(k) * 220, y: H + 200)])
            }
            let scroll = (t * 1.6).truncatingRemainder(dividingBy: 1)
            for k in 0..<22 {
                let z = Double(k) + 1 - scroll
                let y = horizon + (H - horizon) * 1.6 / z
                if y > horizon + 2 && y < H + 10 {
                    ctx.strokeLineSegments(between: [CGPoint(x: 0, y: y), CGPoint(x: W, y: y)])
                }
            }
        }
        ctx.fillVertical(CGRect(x: 0, y: horizon, width: W, height: 60), [C(0xFF2A6D, 0.5), C(0xFF2A6D, 0)])
    })
}

do {
    var rng = RNG(18)
    let curtains = (0..<3).map { _ in (ridge: Ridge(&rng, amp: 90, freq: 0.0025, octaves: 3), base: rng.d(H * 0.38, H * 0.55),
                                       height: rng.d(220, 420), speed: rng.d(0.15, 0.4), hue: rng.d()) }
    let snow = Ridge(&rng, amp: 30, freq: 0.003)
    let pines = (0..<34).map { _ in (x: rng.d(-40, W + 40), h: rng.d(90, 260)) }.sorted { $0.h < $1.h }
    scenes.append(Scene(file: "aurora.mp4", seconds: 16) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x02050F), C(0x071A33), C(0x0D2B45)])
        stars(ctx, 180, count: 260, maxY: H * 0.8, t: t)
        for curtain in curtains {
            let bottom = { (x: Double) in curtain.base + curtain.ridge.y(x + t * 60 * curtain.speed) + sin(x * 0.01 - t * curtain.speed * 3) * 25 }
            let top = { (x: Double) in bottom(x) - curtain.height * (0.7 + 0.3 * sin(x * 0.004 + t * curtain.speed)) }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -20, y: bottom(-20)))
            var x = -20.0
            while x <= W + 20 { path.addLine(to: CGPoint(x: x, y: bottom(x))); x += 10 }
            x = W + 20
            while x >= -20 { path.addLine(to: CGPoint(x: x, y: top(x))); x -= 10 }
            path.closeSubpath()
            let green = RGB(0x3DFFA2).mix(RGB(0x50E3FF), curtain.hue * 0.5)
            ctx.fillLinear(path, [green.cg(0.55), green.cg(0.25), RGB(0xB25CFF).cg(0.12), RGB(0xB25CFF).cg(0)],
                           from: CGPoint(x: 0, y: curtain.base + 60), to: CGPoint(x: 0, y: curtain.base - curtain.height - 120), [0, 0.3, 0.7, 1])
            var streaks = RNG(UInt64(curtain.base))
            for _ in 0..<110 {
                let sx = streaks.d(0, W), phase = streaks.d(0, 6.3)
                let alpha = 0.1 + 0.12 * sin(t * 2 + phase)
                ctx.setStrokeColor(green.cg(max(0, alpha)))
                ctx.setLineWidth(streaks.d(2, 6))
                ctx.strokeLineSegments(between: [CGPoint(x: sx, y: bottom(sx)), CGPoint(x: sx, y: top(sx))])
            }
        }
        ctx.fillRidge({ H * 0.8 + snow.y($0) }, color: C(0xC9D8EA))
        ctx.fillVertical(CGRect(x: 0, y: H * 0.78, width: W, height: H * 0.22), [C(0x3DFFA2, 0.08), C(0x0D2B45, 0.4)])
        for tree in pines {
            pine(ctx, x: tree.x, base: H * 0.84 + snow.y(tree.x) * 0.5, height: tree.h, color: C(0x050A12))
        }
    })
}

do {
    var rng = RNG(19)
    let field = (0..<700).map { _ in (x: rng.d(-1, 1), y: rng.d(-1, 1), z: rng.d(0.05, 1)) }
    scenes.append(Scene(file: "hyperspace.mp4", seconds: 10) { ctx, t in
        ctx.setFillColor(C(0x020208))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.glow(CGPoint(x: W / 2, y: H / 2), 500, RGB(0x4C6FFF), 0.3)
        let travel = t * 0.25 + t * t * 0.02
        ctx.setLineCap(.round)
        for star in field {
            func project(_ distance: Double) -> CGPoint? {
                var z = (star.z - distance).truncatingRemainder(dividingBy: 1)
                if z <= 0 { z += 1 }
                guard z > 0.02 else { return nil }
                return CGPoint(x: W / 2 + star.x / z * W * 0.25, y: H / 2 + star.y / z * W * 0.25)
            }
            guard let now = project(travel), let before = project(travel - 0.01 - t * 0.004) else { continue }
            guard hypot(now.x - before.x, now.y - before.y) < 600 else { continue }
            let z = (star.z - travel).truncatingRemainder(dividingBy: 1)
            let brightness = clamp(1.2 - (z < 0 ? z + 1 : z))
            ctx.setStrokeColor(RGB(0xBFD3FF).mix(RGB(0xFFFFFF), brightness).cg(brightness))
            ctx.setLineWidth(1 + brightness * 3)
            ctx.strokeLineSegments(between: [before, now])
        }
    })
}

do {
    var rng = RNG(20)
    let bursts = (0..<16).map { k in (time: Double(k) * 0.95 + rng.d(0, 0.5), x: rng.d(W * 0.15, W * 0.85), y: rng.d(H * 0.15, H * 0.45),
                                      color: [0xFF4D6D, 0xFFD166, 0x4CC9F0, 0xB5179E, 0x80FFDB, 0xFFFFFF][rng.i(6)],
                                      particles: (0..<110).map { _ in (a: rng.d(0, 6.3), v: rng.d(120, 360)) }) }
    var skyline = RNG(21)
    let towers = (0..<40).map { _ in (x: skyline.d(-40, W), w: skyline.d(50, 140), h: skyline.d(60, 260)) }
    scenes.append(Scene(file: "fireworks.mp4", seconds: 16) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x04040F), C(0x16133A), C(0x2B1E4F)])
        for burst in bursts {
            let since = t - burst.time
            guard since > -1, since < 3.2 else { continue }
            if since < 0 {
                let f = since + 1
                let y = lerp(H, burst.y, 1 - pow(1 - f, 2))
                ctx.glow(CGPoint(x: burst.x, y: y), 16, RGB(0xFFE7B0), 0.9)
                ctx.setStrokeColor(C(0xFFE7B0, 0.35))
                ctx.setLineWidth(2)
                ctx.strokeLineSegments(between: [CGPoint(x: burst.x, y: y), CGPoint(x: burst.x, y: y + 80)])
                continue
            }
            if since < 0.25 { ctx.glow(CGPoint(x: burst.x, y: burst.y), 500, RGB(UInt32(burst.color)), 0.35 * (1 - since / 0.25)) }
            let fade = clamp(1 - since / 3.2)
            for particle in burst.particles {
                func position(_ s: Double) -> CGPoint {
                    let drag = (1 - exp(-s * 1.6)) / 1.6
                    return CGPoint(x: burst.x + cos(particle.a) * particle.v * drag, y: burst.y + sin(particle.a) * particle.v * drag + 60 * s * s)
                }
                let p = position(since), q = position(max(0, since - 0.12))
                ctx.setStrokeColor(C(UInt32(burst.color), fade * 0.8))
                ctx.setLineWidth(2.5)
                ctx.strokeLineSegments(between: [q, p])
                ctx.disc(p, 2.5, C(0xFFFFFF, fade))
            }
        }
        for tower in towers {
            ctx.setFillColor(C(0x07060F))
            ctx.fill(CGRect(x: tower.x, y: H - tower.h, width: tower.w, height: tower.h))
        }
    })
}

do {
    var rng = RNG(22)
    let flakes = (0..<320).map { _ in (x: rng.d(0, W), y: rng.d(0, H), depth: rng.d(0.3, 1), phase: rng.d(0, 6.3)) }
    scenes.append(Scene(file: "snowfall.mp4", seconds: 12) { ctx, t in
        ctx.setFillColor(C(0x000000))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        for flake in flakes {
            let y = (flake.y + t * 90 * flake.depth).truncatingRemainder(dividingBy: H + 40) - 20
            let x = flake.x + sin(t * flake.depth * 1.5 + flake.phase) * 30
            ctx.glow(CGPoint(x: x, y: y), 3 + flake.depth * 7, RGB(0xFFFFFF), 0.5 + flake.depth * 0.5)
        }
    })
    let leaks = (0..<5).map { _ in (x: rng.d(0, W), y: rng.d(0, H), r: rng.d(500, 900), c: [0xFF7A18, 0xFFB347, 0xFF4E50, 0xFFD1A1][rng.i(4)], speed: rng.d(0.2, 0.6), phase: rng.d(0, 6.3)) }
    scenes.append(Scene(file: "light-leaks.mp4", seconds: 10) { ctx, t in
        ctx.setFillColor(C(0x000000))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        for leak in leaks {
            let center = CGPoint(x: leak.x + sin(t * leak.speed + leak.phase) * 400, y: leak.y + cos(t * leak.speed * 0.7 + leak.phase) * 200)
            ctx.glow(center, leak.r, RGB(UInt32(leak.c)), 0.45 + 0.35 * sin(t * leak.speed * 2 + leak.phase))
        }
    })
    let spots = (0..<60).map { _ in (x: rng.d(0, W), y: rng.d(0, H), r: rng.d(20, 90), c: [0xFFD166, 0x06D6A0, 0x118AB2, 0xEF476F, 0xFFFFFF][rng.i(5)], speed: rng.d(10, 40), phase: rng.d(0, 6.3)) }
    scenes.append(Scene(file: "bokeh.mp4", seconds: 10) { ctx, t in
        ctx.setFillColor(C(0x000000))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        for spot in spots {
            let y = (spot.y - t * spot.speed + H).truncatingRemainder(dividingBy: H)
            let alpha = 0.25 + 0.2 * sin(t + spot.phase)
            ctx.disc(CGPoint(x: spot.x + sin(t * 0.3 + spot.phase) * 40, y: y), spot.r, C(UInt32(spot.c), alpha))
        }
    })
}

do {
    var rng = RNG(23)
    let hills = Ridge(&rng, amp: 40, freq: 0.003)
    let craters = (0..<18).map { _ in (x: rng.d(-0.7, 0.7), y: rng.d(-0.7, 0.7), r: rng.d(0.05, 0.2)) }.filter { hypot($0.x, $0.y) + $0.r < 0.95 }
    let pines = (0..<50).map { _ in (x: rng.d(-40, W + 40), h: rng.d(50, 140)) }
    scenes.append(Scene(file: "moonrise.mp4", seconds: 12) { ctx, t in
        ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x050B1E), C(0x13234A), C(0x2D3F6E)])
        stars(ctx, 230, count: 180, maxY: H * 0.7, t: t)
        let moon = CGPoint(x: W * 0.58, y: lerp(H * 0.95, H * 0.36, smooth(0, 1, t / 12)))
        let radius = 210.0
        ctx.glow(moon, 700, RGB(0xD9E4FF), 0.35)
        ctx.fillLinear(CGPath(ellipseIn: CGRect(x: moon.x - radius, y: moon.y - radius, width: radius * 2, height: radius * 2), transform: nil),
                       [C(0xFFFDF2), C(0xD8D4C4)], from: CGPoint(x: moon.x - radius, y: moon.y - radius), to: CGPoint(x: moon.x + radius, y: moon.y + radius))
        for crater in craters {
            ctx.disc(CGPoint(x: moon.x + crater.x * radius, y: moon.y + crater.y * radius), crater.r * radius, C(0xA8A390, 0.35))
        }
        ctx.fillRidge({ H * 0.78 + hills.y($0) }, color: C(0x0A1024))
        for tree in pines {
            pine(ctx, x: tree.x, base: H * 0.8 + hills.y(tree.x), height: tree.h, color: C(0x060914))
        }
    })
}

// MARK: - Writing video

func render(_ scene: Scene) throws {
    let url = output.appendingPathComponent(scene.file)
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(W), AVVideoHeightKey: Int(H),
        AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_400_000, AVVideoExpectedSourceFrameRateKey: FPS,
                                          AVVideoMaxKeyFrameIntervalKey: FPS * 2],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(W), kCVPixelBufferHeightKey as String: Int(H),
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let frames = Int(scene.seconds * Double(FPS))
    for frame in 0..<frames {
        while !input.isReadyForMoreMediaData { usleep(2000) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let buffer else { throw NSError(domain: "render", code: 1) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(W), height: Int(H), bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.translateBy(x: 0, y: H)
        ctx.scaleBy(x: 1, y: -1)
        scene.draw(ctx, Double(frame) / Double(FPS))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(FPS)))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    if writer.status != .completed { throw writer.error ?? NSError(domain: "render", code: 2) }
    print("wrote \(scene.file)")
}

// MARK: - Stills

func still(_ file: String, width: Int, height: Int, opaque: Bool = true, force: Bool = false, _ draw: (CGContext) -> Void) {
    guard force || wanted(file) else { return }
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                        bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue)!
    ctx.translateBy(x: 0, y: Double(height))
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    let url = output.appendingPathComponent(file)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    print("wrote \(file)")
}

func scene(_ file: String) -> Scene { scenes.first { $0.file == file }! }

still("map.png", width: 1920, height: 1080) { ctx in
    ctx.fillVertical(CGRect(x: 0, y: 0, width: W, height: H), [C(0x9FD3E6), C(0x7FC0DA)])
    ctx.setStrokeColor(C(0xFFFFFF, 0.25))
    ctx.setLineWidth(1)
    for k in 0..<20 {
        ctx.strokeLineSegments(between: [CGPoint(x: Double(k) * 100, y: 0), CGPoint(x: Double(k) * 100, y: H)])
        ctx.strokeLineSegments(between: [CGPoint(x: 0, y: Double(k) * 100), CGPoint(x: W, y: Double(k) * 100)])
    }
    var rng = RNG(30)
    let lands: [(CGPoint, Double)] = [(CGPoint(x: 560, y: 470), 420), (CGPoint(x: 1300, y: 600), 470), (CGPoint(x: 1650, y: 230), 200)]
    for (center, radius) in lands {
        let ridge = Ridge(&rng, amp: 0.12, freq: 3, octaves: 3)
        let path = CGMutablePath()
        for k in 0...180 {
            let a = Double(k) / 180 * 2 * .pi
            let r = radius * (1 + ridge.y(a))
            let p = CGPoint(x: center.x + cos(a) * r * 1.15, y: center.y + sin(a) * r * 0.75)
            k == 0 ? path.move(to: p) : path.addLine(to: p)
        }
        path.closeSubpath()
        ctx.addPath(path)
        ctx.setFillColor(C(0xF3E6C4))
        ctx.setStrokeColor(C(0xC9AE7C))
        ctx.setLineWidth(4)
        ctx.drawPath(using: .fillStroke)
    }
    for _ in 0..<26 {
        let land = lands[rng.i(2)]
        let x = land.0.x + rng.d(-0.6, 0.6) * land.1, y = land.0.y + rng.d(-0.4, 0.3) * land.1
        ctx.setFillColor(C(0xB89466))
        ctx.move(to: CGPoint(x: x - 22, y: y + 18))
        ctx.addLine(to: CGPoint(x: x, y: y - 22))
        ctx.addLine(to: CGPoint(x: x + 22, y: y + 18))
        ctx.fillPath()
    }
    let stops = [CGPoint(x: 330, y: 380), CGPoint(x: 760, y: 640), CGPoint(x: 1150, y: 470), CGPoint(x: 1520, y: 760)]
    ctx.setStrokeColor(C(0xD62839))
    ctx.setLineWidth(8)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: [2, 22])
    ctx.move(to: stops[0])
    for k in 1..<stops.count {
        let a = stops[k - 1], b = stops[k]
        ctx.addQuadCurve(to: b, control: CGPoint(x: (a.x + b.x) / 2, y: min(a.y, b.y) - 160))
    }
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    for stop in stops {
        ctx.disc(CGPoint(x: stop.x, y: stop.y + 6), 16, C(0x000000, 0.2))
        ctx.setFillColor(C(0xD62839))
        ctx.move(to: stop)
        ctx.addArc(center: CGPoint(x: stop.x, y: stop.y - 46), radius: 28, startAngle: .pi * 0.8, endAngle: .pi * 0.2, clockwise: false)
        ctx.closePath()
        ctx.fillPath()
        ctx.disc(CGPoint(x: stop.x, y: stop.y - 46), 11, C(0xFFFFFF))
    }
    let rose = CGPoint(x: 1730, y: 930)
    ctx.setStrokeColor(C(0x3B4A5A, 0.8))
    ctx.setLineWidth(3)
    ctx.strokeEllipse(in: CGRect(x: rose.x - 70, y: rose.y - 70, width: 140, height: 140))
    ctx.setFillColor(C(0x3B4A5A))
    ctx.move(to: CGPoint(x: rose.x, y: rose.y - 95))
    ctx.addLine(to: CGPoint(x: rose.x + 18, y: rose.y))
    ctx.addLine(to: CGPoint(x: rose.x - 18, y: rose.y))
    ctx.fillPath()
    ctx.text("N", at: CGPoint(x: rose.x, y: rose.y - 105), size: 36, weight: 0.6, color: C(0x3B4A5A))
}

still("postcard.png", width: 1600, height: 1200) { ctx in
    ctx.setFillColor(C(0xFBF8F1))
    ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
    ctx.saveGState()
    ctx.translateBy(x: 70, y: 70)
    ctx.clip(to: CGRect(x: 0, y: 0, width: 1460, height: 860))
    ctx.scaleBy(x: 1460 / W, y: 1460 / W)
    ctx.translateBy(x: 0, y: -(H - 860 * W / 1460) / 2)
    scene("ocean.mp4").draw(ctx, 9)
    ctx.restoreGState()
    ctx.text("Greetings from the coast", at: CGPoint(x: 800, y: 1080), size: 72, weight: 0.0, color: C(0x2F3A4A), font: "Snell Roundhand")
}

still("badge.png", width: 1024, height: 1024, opaque: false) { ctx in
    let center = CGPoint(x: 512, y: 512)
    ctx.fillLinear(CGPath(ellipseIn: CGRect(x: 32, y: 32, width: 960, height: 960), transform: nil), [C(0xFF9A3C), C(0xE23E57), C(0x6A2C70)],
                   from: CGPoint(x: 512, y: 32), to: CGPoint(x: 512, y: 992))
    ctx.setStrokeColor(C(0xFFFFFF, 0.9))
    ctx.setLineWidth(14)
    ctx.strokeEllipse(in: CGRect(x: 80, y: 80, width: 864, height: 864))
    ctx.disc(CGPoint(x: 512, y: 470), 120, C(0xFFF3D6))
    ctx.saveGState()
    ctx.addPath(CGPath(ellipseIn: CGRect(x: 94, y: 94, width: 836, height: 836), transform: nil))
    ctx.clip()
    ctx.setFillColor(C(0x2B1740))
    ctx.move(to: CGPoint(x: 60, y: 640))
    ctx.addLine(to: CGPoint(x: 330, y: 400))
    ctx.addLine(to: CGPoint(x: 470, y: 520))
    ctx.addLine(to: CGPoint(x: 660, y: 340))
    ctx.addLine(to: CGPoint(x: 980, y: 640))
    ctx.addLine(to: CGPoint(x: 980, y: 1000))
    ctx.addLine(to: CGPoint(x: 60, y: 1000))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.text("HORIZONS", at: CGPoint(x: center.x, y: 800), size: 120, weight: 0.7, color: C(0xFFFFFF), kern: 8)
}

still("ticket.png", width: 1400, height: 560, opaque: false) { ctx in
    let body = CGPath(roundedRect: CGRect(x: 10, y: 10, width: 1380, height: 540), cornerWidth: 40, cornerHeight: 40, transform: nil)
    ctx.addPath(body)
    ctx.setFillColor(C(0xFFF4DC))
    ctx.fillPath()
    ctx.setFillColor(C(0xE76F51))
    ctx.addPath(body)
    ctx.clip()
    ctx.fill(CGRect(x: 0, y: 0, width: 1400, height: 120))
    ctx.text("EXPRESS", at: CGPoint(x: 60, y: 84), size: 64, weight: 0.7, color: C(0xFFFFFF), center: false, kern: 10)
    ctx.text("No. 0612", at: CGPoint(x: 1340 - 220, y: 80), size: 44, weight: 0.4, color: C(0xFFFFFF), center: false)
    ctx.text("DAWN RIDGE", at: CGPoint(x: 60, y: 260), size: 76, weight: 0.6, color: C(0x264653), center: false)
    ctx.text("→  SANDY BAY", at: CGPoint(x: 60, y: 360), size: 76, weight: 0.6, color: C(0x264653), center: false)
    ctx.text("CAR 4 · SEAT 12A · 07:15", at: CGPoint(x: 60, y: 470), size: 40, weight: 0.3, color: C(0x6B705C), center: false)
    ctx.setStrokeColor(C(0x264653, 0.5))
    ctx.setLineWidth(4)
    ctx.setLineDash(phase: 0, lengths: [14, 14])
    ctx.strokeLineSegments(between: [CGPoint(x: 1060, y: 130), CGPoint(x: 1060, y: 550)])
    ctx.setLineDash(phase: 0, lengths: [])
    var rng = RNG(40)
    var x = 1110.0
    while x < 1330 {
        let w = Double(rng.i(3) + 1) * 4
        ctx.setFillColor(C(0x264653))
        ctx.fill(CGRect(x: x, y: 180, width: w, height: 320))
        x += w + Double(rng.i(3) + 1) * 4
    }
}

// MARK: - Audio

let rate = 44100.0

final class Track {
    var left: [Float], right: [Float]
    init(seconds: Double) {
        left = [Float](repeating: 0, count: Int(seconds * rate))
        right = left
    }
    var count: Int { left.count }

    func add(_ start: Double, _ samples: [Float], pan: Double = 0, gain: Double = 1) {
        let offset = Int(start * rate)
        let l = Float(gain * sqrt(0.5 * (1 - pan))), r = Float(gain * sqrt(0.5 * (1 + pan)))
        for (i, s) in samples.enumerated() where offset + i < count && offset + i >= 0 {
            left[offset + i] += s * l
            right[offset + i] += s * r
        }
    }

    func echo(time: Double, feedback: Float, mix: Float) {
        let d = Int(time * rate)
        var l = left, r = right
        for i in d..<count {
            l[i] += r[i - d] * feedback
            r[i] += l[i - d] * feedback
        }
        for i in 0..<count {
            left[i] += (l[i] - left[i]) * mix
            right[i] += (r[i] - right[i]) * mix
        }
    }

    func write(_ file: String, bitRate: Int = 128_000, peak: Float = 0.89, fadeOut: Double = 0) throws {
        if fadeOut > 0 {
            let n = Int(fadeOut * rate)
            for i in 0..<n {
                let g = Float(i) / Float(n)
                left[count - 1 - i] *= g
                right[count - 1 - i] *= g
            }
        }
        let loudest = max(left.map(abs).max() ?? 1, right.map(abs).max() ?? 1)
        let scale = loudest > 0 ? peak / loudest : 1
        let url = output.appendingPathComponent(file)
        try? FileManager.default.removeItem(at: url)
        let audio = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: bitRate,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        var position = 0
        while position < count {
            let n = min(8192, count - position)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            buffer.frameLength = AVAudioFrameCount(n)
            for i in 0..<n {
                buffer.floatChannelData![0][i] = left[position + i] * scale
                buffer.floatChannelData![1][i] = right[position + i] * scale
            }
            try audio.write(from: buffer)
            position += n
        }
        print("wrote \(file)")
    }
}

func freq(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

func tone(_ seconds: Double, _ f: Double, harmonics: [Double] = [1], attack: Double = 0.01, decay: Double? = nil, release: Double = 0.05,
          detune: Double = 0) -> [Float] {
    let n = Int(seconds * rate)
    var out = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / rate
        var env = min(1, t / attack)
        if let decay { env *= exp(-t / decay) }
        env *= min(1, (seconds - t) / release)
        var s = 0.0
        for (k, a) in harmonics.enumerated() where a != 0 {
            s += a * sin(2 * .pi * f * Double(k + 1) * t + detune * t)
        }
        out[i] = Float(s * env)
    }
    return out
}

func bell(_ seconds: Double, _ f: Double, decay: Double) -> [Float] {
    let n = Int(seconds * rate)
    return (0..<n).map { i in
        let t = Double(i) / rate
        let env = min(1, t / 0.004) * exp(-t / decay)
        return Float(env * (sin(2 * .pi * f * t) + 0.35 * sin(2 * .pi * f * 2.76 * t) * exp(-t / (decay * 0.3)) + 0.2 * sin(2 * .pi * f * 5.4 * t) * exp(-t / (decay * 0.15))))
    }
}

func pluck(_ seconds: Double, _ f: Double, seed: UInt64, damping: Float = 0.996) -> [Float] {
    var rng = RNG(seed)
    let period = max(2, Int(rate / f))
    var ring = (0..<period).map { _ in Float(rng.d(-1, 1)) }
    let n = Int(seconds * rate)
    var out = [Float](repeating: 0, count: n)
    var index = 0
    for i in 0..<n {
        let next = (index + 1) % period
        let value = (ring[index] + ring[next]) * 0.5 * damping
        out[i] = ring[index]
        ring[index] = value
        index = next
    }
    return out
}

func noise(_ seconds: Double, seed: UInt64, color: Double = 0) -> [Float] {
    var rng = RNG(seed)
    var state = 0.0
    return (0..<Int(seconds * rate)).map { _ in
        let white = rng.d(-1, 1)
        if color == 0 { return Float(white) }
        state = state * color + white * (1 - color)
        return Float(state)
    }
}

func shaped(_ samples: [Float], _ envelope: (Double) -> Double) -> [Float] {
    samples.enumerated().map { $0.element * Float(envelope(Double($0.offset) / rate)) }
}

func bandpass(_ samples: [Float], q: Double = 2, center: (Double) -> Double) -> [Float] {
    var low = 0.0, band = 0.0
    return samples.enumerated().map { i, x in
        let f = 2 * sin(.pi * min(center(Double(i) / rate), rate / 6) / rate)
        low += f * band
        let high = Double(x) - low - band / q
        band += f * high
        return Float(band)
    }
}

func kick() -> [Float] {
    (0..<Int(0.45 * rate)).map { i in
        let t = Double(i) / rate
        let f = 45 + 90 * exp(-t / 0.04)
        return Float(sin(2 * .pi * f * t) * exp(-t / 0.16))
    }
}

func snare(seed: UInt64, tail: Double = 0.12) -> [Float] {
    let n = noise(tail * 4, seed: seed)
    return n.enumerated().map { i, x in
        let t = Double(i) / rate
        return Float(Double(x) * 0.6 * exp(-t / tail) + 0.5 * sin(2 * .pi * 185 * t) * exp(-t / 0.05))
    }
}

func hat(seed: UInt64) -> [Float] {
    var previous: Float = 0
    return noise(0.08, seed: seed).enumerated().map { i, x in
        let high = x - previous
        previous = x
        return high * Float(exp(-Double(i) / rate / 0.018))
    }
}

func music(_ file: String, bpm: Double, bars: Int, chords: [[Double]], build: (Track, Double, Int, [Double]) -> Void) throws {
    guard wanted(file) else { return }
    let beat = 60 / bpm
    let track = Track(seconds: Double(bars) * beat * 4 + 4)
    for bar in 0..<bars {
        build(track, Double(bar) * beat * 4, bar, chords[bar % chords.count])
    }
    track.echo(time: beat * 0.75, feedback: 0.35, mix: 0.25)
    try track.write(file, fadeOut: 4)
}

let dawnChords: [[Double]] = [[48, 64, 67, 71], [45, 64, 67, 72], [41, 65, 69, 72], [43, 62, 67, 71]]
try music("music-dawn.m4a", bpm: 72, bars: 32, chords: dawnChords) { track, start, bar, chord in
    let length = 60 / 72.0 * 4
    for note in chord.dropFirst() {
        track.add(start, tone(length + 1.2, freq(note), harmonics: [1, 0.25, 0.12], attack: 1.0, release: 1.2, detune: 0.9), pan: -0.3, gain: 0.07)
        track.add(start, tone(length + 1.2, freq(note), harmonics: [1, 0.2], attack: 1.2, release: 1.2, detune: -1.1), pan: 0.3, gain: 0.07)
    }
    track.add(start, tone(length, freq(chord[0] - 12), harmonics: [1, 0.3], attack: 0.3, release: 0.8), gain: 0.16)
    guard bar >= 4 else { return }
    var rng = RNG(UInt64(bar) + 900)
    let tones = chord.dropFirst().map { $0 + 12 }
    for step in 0..<8 where rng.d() < (bar >= 12 ? 0.85 : 0.55) {
        track.add(start + Double(step) * length / 8, bell(1.6, freq(tones[rng.i(tones.count)] + (rng.d() < 0.3 ? 12 : 0)), decay: 0.5),
                  pan: step % 2 == 0 ? -0.5 : 0.5, gain: 0.05)
    }
}

let journeyChords: [[Double]] = [[50, 62, 66, 69], [45, 61, 64, 69], [47, 62, 66, 71], [43, 62, 67, 71]]
try music("music-journey.m4a", bpm: 112, bars: 48, chords: journeyChords) { track, start, bar, chord in
    let beat = 60 / 112.0
    let drums = bar >= 4 && bar < 44
    for b in 0..<4 {
        let t = start + Double(b) * beat
        if drums {
            if b == 0 || b == 2 { track.add(t, kick(), gain: 0.55) }
            if b == 2 && bar % 2 == 1 { track.add(t + beat * 0.5, kick(), gain: 0.4) }
            if b == 1 || b == 3 { track.add(t, snare(seed: UInt64(bar * 4 + b)), gain: 0.3) }
            for half in 0..<2 { track.add(t + Double(half) * beat / 2, hat(seed: UInt64(bar * 8 + b * 2 + half)), pan: 0.3, gain: half == 0 ? 0.12 : 0.18) }
        }
        for half in 0..<2 {
            let note = chord[0] - 12 + (half == 1 && b % 2 == 1 ? 12 : 0)
            track.add(t + Double(half) * beat / 2, tone(beat / 2 * 0.9, freq(note), harmonics: [1, 0.3, 0.11], attack: 0.005, decay: 0.25),
                      gain: bar >= 2 ? 0.22 : 0)
        }
        if b == 1 || b == 3 {
            for (k, note) in chord.dropFirst().enumerated() {
                track.add(t + beat / 2 + Double(k) * 0.012, pluck(1.2, freq(note), seed: UInt64(bar * 10 + k)), pan: -0.4, gain: 0.12)
            }
        }
    }
    guard bar >= 12 && bar < 44 else { return }
    let scale: [Double] = [74, 76, 78, 81, 83, 86]
    var rng = RNG(UInt64(bar) + 300)
    for step in 0..<8 where rng.d() < 0.6 {
        track.add(start + Double(step) * beat / 2, pluck(0.9, freq(scale[rng.i(scale.count)]), seed: UInt64(bar * 20 + step), damping: 0.993),
                  pan: 0.45, gain: 0.14)
    }
}

let nightChords: [[Double]] = [[45, 60, 64, 69], [41, 60, 65, 69], [48, 60, 64, 67], [43, 59, 62, 67]]
try music("music-night.m4a", bpm: 100, bars: 50, chords: nightChords) { track, start, bar, chord in
    let beat = 0.6
    let drums = bar >= 4 && bar < 46
    for b in 0..<4 {
        let t = start + Double(b) * beat
        if drums {
            track.add(t, kick(), gain: 0.55)
            if b == 1 || b == 3 { track.add(t, snare(seed: UInt64(bar * 4 + b + 50), tail: 0.25), gain: 0.32) }
            track.add(t + beat / 2, hat(seed: UInt64(bar * 4 + b + 70)), pan: -0.3, gain: 0.15)
        }
        for eighth in 0..<2 {
            track.add(t + Double(eighth) * beat / 2, tone(beat / 2 * 0.8, freq(chord[0] - 12), harmonics: [1, 0.5, 0.33, 0.25], attack: 0.004, decay: 0.18), gain: 0.15)
        }
    }
    track.add(start, tone(beat * 4 + 0.8, freq(chord[1]), harmonics: [1, 0.5, 0.33], attack: 0.6, release: 0.8, detune: 1.3), pan: -0.5, gain: 0.05)
    track.add(start, tone(beat * 4 + 0.8, freq(chord[3]), harmonics: [1, 0.5, 0.33], attack: 0.6, release: 0.8, detune: -1.3), pan: 0.5, gain: 0.05)
    guard bar >= 2 else { return }
    let arp = chord.dropFirst() + [chord[1] + 12]
    for step in 0..<16 {
        let note = Array(arp)[step % 4] + 12
        track.add(start + Double(step) * beat / 4, tone(beat / 4, freq(note), harmonics: [1, 0, 0.33, 0, 0.2], attack: 0.003, decay: 0.08),
                  pan: step % 2 == 0 ? -0.35 : 0.35, gain: 0.07)
    }
}

func ambience(_ file: String, seconds: Double, _ build: (Track) -> Void) throws {
    guard wanted(file) else { return }
    let track = Track(seconds: seconds)
    build(track)
    try track.write(file, bitRate: 96_000, peak: 0.7)
}

try ambience("ocean.m4a", seconds: 40) { track in
    for (side, pan) in [(0, -0.7), (1, 0.7)] {
        let surf = noise(40, seed: UInt64(10 + side), color: 0.985)
        let hiss = noise(40, seed: UInt64(20 + side), color: 0.6)
        let phase = Double(side) * 1.3
        track.add(0, shaped(surf, { t in 0.4 + pow(max(0, sin(2 * .pi * t / 7.5 + phase)), 2) * 1.6 }), pan: pan, gain: 2.5)
        track.add(0, shaped(hiss, { t in pow(max(0, sin(2 * .pi * t / 7.5 + phase - 0.4)), 6) }), pan: pan, gain: 0.25)
    }
}

try ambience("rain.m4a", seconds: 40) { track in
    track.add(0, noise(40, seed: 31, color: 0.7), pan: -0.5, gain: 0.5)
    track.add(0, noise(40, seed: 32, color: 0.7), pan: 0.5, gain: 0.5)
    var rng = RNG(33)
    for _ in 0..<900 {
        track.add(rng.d(0, 39.9), tone(0.04, rng.d(1500, 4200), decay: 0.008), pan: rng.d(-1, 1), gain: rng.d(0.05, 0.25))
    }
}

try ambience("birds.m4a", seconds: 30) { track in
    track.add(0, noise(30, seed: 41, color: 0.995), gain: 0.8)
    var rng = RNG(42)
    var t = 0.3
    while t < 29 {
        let pan = rng.d(-0.8, 0.8), base = rng.d(2400, 4200), chirps = rng.i(4) + 3
        for k in 0..<chirps {
            let length = rng.d(0.05, 0.12), up = rng.d(1.1, 1.6)
            let chirp = (0..<Int(length * rate)).map { i -> Float in
                let u = Double(i) / rate / length
                let f = base * (1 + (up - 1) * u)
                return Float(sin(2 * .pi * f * Double(i) / rate) * sin(.pi * u))
            }
            track.add(t + Double(k) * (length + 0.05), chirp, pan: pan, gain: 0.25)
        }
        t += rng.d(0.6, 2.2)
    }
}

try ambience("crickets.m4a", seconds: 30) { track in
    track.add(0, noise(30, seed: 51, color: 0.995), gain: 0.5)
    for (k, carrier) in [4600.0, 5150.0].enumerated() {
        let pulses = (0..<Int(30 * rate)).map { i -> Float in
            let t = Double(i) / rate + Double(k) * 0.37
            let train = (t.truncatingRemainder(dividingBy: 1.1)) < 0.5 ? 1.0 : 0
            let pulse = (t * 30).truncatingRemainder(dividingBy: 1) < 0.45 ? 1.0 : 0
            return Float(sin(2 * .pi * carrier * t) * train * pulse)
        }
        track.add(0, pulses, pan: k == 0 ? -0.6 : 0.6, gain: 0.12)
    }
}

try ambience("train.m4a", seconds: 30) { track in
    let rumble = noise(30, seed: 61, color: 0.992)
    track.add(0, shaped(rumble, { t in 1 + 0.2 * sin(t * 1.3) }), pan: -0.2, gain: 3)
    track.add(0, noise(30, seed: 62, color: 0.992), pan: 0.2, gain: 3)
    var t = 0.2
    while t < 29.5 {
        for k in 0..<2 {
            let clack = bandpass(noise(0.06, seed: UInt64(t * 100) + UInt64(k)), center: { _ in 1800 })
            track.add(t + Double(k) * 0.13, shaped(clack, { exp(-$0 / 0.015) }), gain: 1.2)
            track.add(t + Double(k) * 0.13, tone(0.12, 160, decay: 0.03), gain: 0.4)
        }
        t += 1.05
    }
}

func effect(_ file: String, seconds: Double, _ build: (Track) -> Void) throws {
    guard wanted(file) else { return }
    let track = Track(seconds: seconds)
    build(track)
    try track.write(file, peak: 0.85)
}

try effect("whoosh.m4a", seconds: 2.5) { track in
    let swept = bandpass(noise(2.5, seed: 71), q: 1.5) { t in t < 1.1 ? 300 + 2700 * (t / 1.1) : 3000 - 2400 * min(1, (t - 1.1) / 1.4) }
    let envelope = { (t: Double) in t < 1.1 ? pow(t / 1.1, 2) : exp(-(t - 1.1) / 0.35) }
    track.add(0, shaped(swept, envelope), pan: -0.6)
    track.add(0.04, shaped(swept, envelope), pan: 0.6, gain: 0.8)
}

try effect("chime.m4a", seconds: 4) { track in
    track.add(0, bell(4, 880, decay: 1.2), pan: -0.2, gain: 0.5)
    track.add(0.22, bell(3.7, 1318.5, decay: 1.0), pan: 0.2, gain: 0.4)
    track.add(0.44, bell(3.5, 1760, decay: 0.9), gain: 0.3)
}

try effect("fireworks.m4a", seconds: 16) { track in
    var rng = RNG(81)
    var t = 0.2
    while t < 14 {
        let whistle = (0..<Int(0.8 * rate)).map { i -> Float in
            let u = Double(i) / rate
            return Float(sin(2 * .pi * (1200 * u + 700 * u * u)) * 0.2 * sin(.pi * u / 0.8))
        }
        let pan = rng.d(-0.7, 0.7)
        track.add(t, whistle, pan: pan, gain: 0.5)
        track.add(t + 0.8, shaped(noise(1.6, seed: rng.next(), color: 0.97), { exp(-$0 / 0.35) }), pan: pan, gain: 4)
        track.add(t + 0.8, tone(0.8, 55, decay: 0.2), pan: pan, gain: 0.8)
        for _ in 0..<60 {
            track.add(t + 1 + rng.d(0, 1.6), shaped(noise(0.01, seed: rng.next()), { exp(-$0 / 0.002) }), pan: pan + rng.d(-0.3, 0.3), gain: rng.d(0.2, 0.6))
        }
        t += rng.d(0.8, 1.6)
    }
}

try effect("shutter.m4a", seconds: 0.6) { track in
    for (k, at) in [0.0, 0.11].enumerated() {
        track.add(at, shaped(bandpass(noise(0.05, seed: UInt64(90 + k)), center: { _ in 2500 }), { exp(-$0 / 0.01) }), gain: 1)
    }
}

// MARK: - Narration

let lines = [
    "Every day begins with a little light.",
    "Out by the water, everything slows down.",
    "Then the road calls, and we keep moving.",
    "As the sun goes down, the world starts to glow.",
    "And when night falls, the sky puts on a show.",
]
for (index, line) in lines.enumerated() {
    let file = "narration-\(index + 1).m4a"
    guard wanted(file) else { continue }
    let aiff = FileManager.default.temporaryDirectory.appendingPathComponent("narration-\(index + 1).aiff")
    for (tool, arguments) in [("/usr/bin/say", ["-v", "Samantha", "-r", "165", "-o", aiff.path, line]),
                              ("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac@44100", "-b", "64000", aiff.path, output.appendingPathComponent(file).path])] {
        let process = try Process.run(URL(fileURLWithPath: tool), arguments: arguments)
        process.waitUntilExit()
    }
    print("wrote \(file)")
}

// MARK: - Video, last, in parallel

let pending = scenes.filter { wanted($0.file) }
if let preview = ProcessInfo.processInfo.environment["PREVIEW"].flatMap(Double.init) {
    for scene in pending {
        still(scene.file.replacingOccurrences(of: ".mp4", with: "-preview.png"), width: Int(W), height: Int(H), force: true) { scene.draw($0, min(preview, scene.seconds - 0.1)) }
    }
    exit(0)
}
DispatchQueue.concurrentPerform(iterations: pending.count) { index in
    do { try render(pending[index]) } catch { print("failed \(pending[index].file): \(error)") }
}
