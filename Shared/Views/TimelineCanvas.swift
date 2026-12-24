import CoreMedia
import MontageEngine
import SwiftUI

/// The ruler and the lanes, with every clip, drawn in one canvas rather than
/// a view for each, so long projects stay smooth to zoom and scroll. Only a
/// window of the timeline about the part in sight is drawn: the canvas sits
/// at `origin` along the lanes, and is redrawn as they scroll.
///
/// The playhead is drawn over it separately, since it moves every frame
/// while playing and nothing here needs to.
struct TimelineCanvas: View {
    let layout: TimelineLayout
    /// Where the canvas's leading edge is, along the lanes.
    let origin: Double
    let media: [MediaItem.ID: MediaItem]
    let frames: FrameTime
    var selected: Set<Clip.ID> = []
    var selectedTransition: ClipTransition.ID?
    var hovered: Clip.ID?
    /// The clips whose fades can be dragged.
    var fadeHandles: Set<Clip.ID> = []
    var markers: [Marker] = []
    var selectedMarker: Marker.ID?
    var markedIn: CMTime?
    var markedOut: CMTime?
    /// Where a drag has snapped to, to show the line it's snapped to.
    var snapTime: CMTime?
    /// How far linked clips have slipped out of sync with the clips they're
    /// linked to.
    var syncOffsets: [Clip.ID: CMTime] = [:]
    var thumbnails: [MediaItem.ID: CGImage] = [:]
    var stripFrames: [StripFrame: CGImage] = [:]
    var waveforms: [MediaItem.ID: WaveformPeaks] = [:]
    /// Whether the first lane says how to fill the timeline.
    var showsEmptyMessage = false
    /// How wide the part of the lanes in sight is, for the empty lanes'
    /// outlines.
    var viewportWidth: Double = 0

    @Environment(\.displayScale) private var displayScale

    #if os(macOS)
    nonisolated static let handleWidth = 8.0
    #else
    nonisolated static let handleWidth = 14.0
    #endif

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: -origin, y: 0)
            let visible = origin...(origin + size.width)
            drawLanes(in: &context, visible: visible)
            drawRuler(in: &context, visible: visible)
            drawMarks(in: &context, visible: visible)
        }
    }

    // MARK: - Lanes

    private func drawLanes(in context: inout GraphicsContext, visible: ClosedRange<Double>) {
        let tracks = layout.rows.compactMap(\.track)
        let solo = (any: tracks.contains(where: \.isSolo), video: tracks.contains { $0.isSolo && $0.kind == .video })
        if layout.captionHeight > 0 {
            var separator = Path()
            separator.move(to: CGPoint(x: visible.lowerBound, y: layout.tracksTop - 0.5))
            separator.addLine(to: CGPoint(x: visible.upperBound, y: layout.tracksTop - 0.5))
            context.stroke(separator, with: .style(.separator), lineWidth: 0.5)
        }
        for (index, row) in layout.rows.enumerated() {
            let top = layout.rowTop(index)
            var separator = Path()
            separator.move(to: CGPoint(x: visible.lowerBound, y: top + TimelineLayout.trackHeight - 0.5))
            separator.addLine(to: CGPoint(x: visible.upperBound, y: top + TimelineLayout.trackHeight - 0.5))
            context.stroke(separator, with: .style(.separator), lineWidth: 0.5)

            guard let track = row.track, !track.clips.isEmpty else {
                drawEmptyLane(index, in: &context, isFirst: index == 0)
                continue
            }
            // A hidden or muted track's clips are left out of playback, as
            // are those of tracks that aren't soloed while others are.
            let isOff = track.kind == .video ? !track.isSeen(videoSoloed: solo.video) : !track.isHeard(anySoloed: solo.any)
            if track.isLocked { drawLock(row: index, in: &context, visible: visible) }
            for clip in track.clips
            where layout.x(clip.timelineRange.end) >= visible.lowerBound && layout.x(clip.timelineStart) <= visible.upperBound {
                var clipContext = context
                if isOff { clipContext.opacity = 0.4 }
                drawClip(clip, on: track, row: index, in: &clipContext, visible: visible)
            }
            for transition in row.transitions {
                let rect = layout.rect(of: transition, inRow: index)
                guard rect.maxX >= visible.lowerBound, rect.minX <= visible.upperBound else { continue }
                var transitionContext = context
                if isOff { transitionContext.opacity = 0.4 }
                drawTransition(transition, in: rect, context: &transitionContext)
            }
        }
    }

    /// Diagonal stripes along a locked track's lane.
    private func drawLock(row: Int, in context: inout GraphicsContext, visible: ClosedRange<Double>) {
        let top = layout.rowTop(row)
        let height = TimelineLayout.trackHeight
        var stripes = Path()
        var x = (visible.lowerBound / 12).rounded(.down) * 12 - height
        while x < visible.upperBound {
            stripes.move(to: CGPoint(x: x, y: top + height))
            stripes.addLine(to: CGPoint(x: x + height, y: top))
            x += 12
        }
        var lane = context
        lane.clip(to: Path(CGRect(x: visible.lowerBound, y: top, width: visible.upperBound - visible.lowerBound, height: height)))
        lane.stroke(stripes, with: .color(.secondary.opacity(0.25)), lineWidth: 1)
    }

    /// A transition as a box over its cut, crossed from corner to corner the
    /// way the two pictures cross.
    private func drawTransition(_ transition: PlacedTransition, in rect: CGRect, context: inout GraphicsContext) {
        let isSelected = transition.id == selectedTransition
        let shape = RoundedRectangle(cornerRadius: 4).path(in: rect)
        context.fill(shape, with: .color(.black.opacity(0.55)))
        context.fill(shape, with: .linearGradient(
            Gradient(colors: [.white.opacity(0.5), .white.opacity(0.1)]),
            startPoint: CGPoint(x: rect.minX, y: rect.midY), endPoint: CGPoint(x: rect.maxX, y: rect.midY)
        ))
        var cross = Path()
        let inner = rect.insetBy(dx: 3, dy: 3)
        cross.move(to: CGPoint(x: inner.minX, y: inner.maxY))
        cross.addLine(to: CGPoint(x: inner.maxX, y: inner.minY))
        cross.move(to: CGPoint(x: inner.minX, y: inner.minY))
        cross.addLine(to: CGPoint(x: inner.maxX, y: inner.maxY))
        context.stroke(cross, with: .color(.white.opacity(0.7)), lineWidth: 1)
        context.stroke(shape, with: .color(isSelected ? .yellow : .white.opacity(0.85)), lineWidth: isSelected ? 2.5 : 1)
    }

    private func drawEmptyLane(_ index: Int, in context: inout GraphicsContext, isFirst: Bool) {
        let rect = CGRect(
            x: 0, y: layout.rowTop(index) + TimelineLayout.laneInset + 2,
            width: max(0, viewportWidth - 6), height: TimelineLayout.trackHeight - TimelineLayout.laneInset * 2 - 4
        )
        let outline = RoundedRectangle(cornerRadius: 6).path(in: rect)
        context.stroke(outline, with: .style(.tertiary), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        if isFirst && showsEmptyMessage {
            let text = Text("Timeline.Empty").font(.caption).foregroundStyle(.secondary)
            context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
        }
    }

    private func color(for clip: Clip, on track: Track) -> Color {
        if track.kind == .audio { return .green }
        switch clip.content {
        case .text: return .orange
        case .shape: return .pink
        case .image: return .indigo
        case .media(let id): return media[id]?.kind == .image ? .indigo : .blue
        }
    }

    /// A text clip's words in their own colour, or a shape clip's shape, along
    /// the clip under its label, so they read apart from media at a glance.
    private func drawContent(of clip: Clip, in rect: CGRect, context: inout GraphicsContext, visible: ClosedRange<Double>) {
        let band = CGRect(x: max(rect.minX, visible.lowerBound) + 6, y: rect.minY + 18, width: 0, height: rect.height - 22)
        guard band.height > 6 else { return }
        switch clip.content {
        case .text(let text):
            let colour = text.style.fill.color.value
            let preview = Text(verbatim: clip.title(media: media))
                .font(.system(size: min(band.height * 0.75, 16), weight: .bold, design: .serif))
                .foregroundStyle(Color(.sRGB, red: colour.red, green: colour.green, blue: colour.blue).opacity(0.9))
            context.draw(preview, at: CGPoint(x: band.minX, y: band.midY), anchor: .leading)
        case .shape(let shape):
            let size = shape.size.value
            let height = band.height - 4
            let aspect = size.height > 0 ? min(max(size.width / size.height, 0.5), 3) : 3
            let box = CGRect(x: band.minX, y: band.minY + 2, width: height * aspect, height: shape.kind == .line ? 0 : height)
            let resolved = shape.resolved(at: .zero)
            let path = Path(ShapeRenderer.path(of: resolved, in: shape.kind == .line ? box.offsetBy(dx: 0, dy: height / 2) : box))
            let colour = resolved.fill.style == .none ? resolved.stroke?.color ?? .white : resolved.fill.color
            let swatch = Color(.sRGB, red: colour.red, green: colour.green, blue: colour.blue)
            if shape.kind == .line || resolved.fill.style == .none {
                context.stroke(path, with: .color(swatch), lineWidth: 2)
            } else {
                context.fill(path, with: .color(swatch))
                context.stroke(path, with: .color(.white.opacity(0.6)), lineWidth: 1)
            }
        case .media, .image:
            break
        }
    }

    private func drawClip(_ clip: Clip, on track: Track, row: Int, in context: inout GraphicsContext, visible: ClosedRange<Double>) {
        let rect = layout.rect(of: clip, inRow: row)
        let shape = RoundedRectangle(cornerRadius: 5).path(in: rect)
        let color = color(for: clip, on: track)
        context.fill(shape, with: .color(color.opacity(0.75)))

        context.drawLayer { layer in
            layer.clip(to: shape)
            if track.kind == .video, let id = clip.mediaID, let image = thumbnails[id] {
                if media[id]?.kind == .video {
                    drawFilmstrip(of: clip, mediaID: id, poster: image, in: rect, context: &layer, visible: visible)
                } else {
                    drawThumbnails(image, in: rect, context: &layer, visible: visible)
                }
            }
            drawContent(of: clip, in: rect, context: &layer, visible: visible)
            if let id = clip.mediaID, let peaks = waveforms[id], track.kind == .audio || !clip.isAudioDetached {
                drawWaveform(peaks, of: clip, in: rect, context: &layer, visible: visible, onPicture: track.kind == .video)
            }
            if track.kind == .audio || !clip.isAudioDetached {
                drawFades(of: clip, in: rect, context: &layer)
            }
            if clip.id == hovered {
                layer.fill(shape, with: .color(.white.opacity(0.15)))
            }
            // Kept in sight at the leading edge when the clip's start is
            // scrolled away.
            var labelX = max(rect.minX, visible.lowerBound) + 6
            // Clear of a selected clip's start handle, and of its fade's.
            if selected.contains(clip.id) { labelX = max(labelX, rect.minX + min(Self.handleWidth, rect.width / 3) + 4) }
            if fadeHandles.contains(clip.id), let handle = layout.fadeHandle(of: clip, edge: .start, inRow: row),
               abs(handle.x - labelX) < 40 {
                labelX = max(labelX, handle.x + TimelineLayout.fadeHandleSize / 2 + 4)
            }
            layer.addFilter(.shadow(color: .black.opacity(0.6), radius: 1.5))
            // A video whose sound has been detached says so.
            if clip.isAudioDetached {
                let symbol = layer.resolve(Text(Image(systemName: "speaker.slash.fill")).font(.caption2).foregroundStyle(.white))
                layer.draw(symbol, at: CGPoint(x: labelX, y: rect.minY + 3), anchor: .topLeading)
                labelX += symbol.measure(in: rect.size).width + 4
            }
            if clip.linkID != nil {
                let symbol = layer.resolve(Text(Image(systemName: "link")).font(.caption2).foregroundStyle(.white))
                layer.draw(symbol, at: CGPoint(x: labelX, y: rect.minY + 3), anchor: .topLeading)
                labelX += symbol.measure(in: rect.size).width + 4
            }
            for name in clip.retimingSymbols {
                let symbol = layer.resolve(Text(Image(systemName: name)).font(.caption2).foregroundStyle(.white))
                layer.draw(symbol, at: CGPoint(x: labelX, y: rect.minY + 3), anchor: .topLeading)
                labelX += symbol.measure(in: rect.size).width + 4
            }
            // Slipped out of sync, by how many frames.
            if let offset = syncOffsets[clip.id] {
                let frames = Int64((offset.seconds / self.frames.frameDuration.seconds).rounded())
                let badge = layer.resolve(Text(verbatim: frames > 0 ? "+\(frames)" : "\(frames)")
                    .font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.white))
                let size = badge.measure(in: rect.size)
                let box = CGRect(x: labelX, y: rect.minY + 2, width: size.width + 8, height: size.height + 2)
                layer.fill(RoundedRectangle(cornerRadius: 3).path(in: box), with: .color(.red))
                layer.draw(badge, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
                labelX = box.maxX + 4
            }
            let label = Text(verbatim: clip.title(media: media)).font(.caption2.weight(.medium)).foregroundStyle(.white)
            layer.draw(label, at: CGPoint(x: labelX, y: rect.minY + 3), anchor: .topLeading)
        }

        context.stroke(shape, with: .color(color), lineWidth: 1)
        if selected.contains(clip.id) {
            drawSelection(rect, in: &context)
        }
        if fadeHandles.contains(clip.id) { drawFadeHandles(of: clip, row: row, in: &context) }
    }

    /// A dot at the end of each fade, to drag it by.
    private func drawFadeHandles(of clip: Clip, row: Int, in context: inout GraphicsContext) {
        for edge in [ClipEdge.start, .end] {
            guard let point = layout.fadeHandle(of: clip, edge: edge, inRow: row) else { continue }
            let size = TimelineLayout.fadeHandleSize
            let dot = Path(ellipseIn: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
            context.fill(dot, with: .color(.white))
            context.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 1)
        }
    }

    /// The clip's media's picture, again and again along it.
    /// A video clip's frames along it, from the part of the media it plays,
    /// each its poster frame until its own is made.
    private func drawFilmstrip(
        of clip: Clip, mediaID: MediaItem.ID, poster: CGImage, in rect: CGRect,
        context: inout GraphicsContext, visible: ClosedRange<Double>
    ) {
        context.opacity = 0.85
        for tile in TimelineFilmstrip.tiles(of: clip, mediaID: mediaID, in: rect, poster: poster, visible: visible) {
            let image = stripFrames[tile.frame] ?? poster
            context.draw(context.resolve(Image(decorative: image, scale: displayScale)), in: tile.rect)
        }
        context.opacity = 1
        drawNameShade(in: rect, context: &context)
    }

    private func drawThumbnails(_ image: CGImage, in rect: CGRect, context: inout GraphicsContext, visible: ClosedRange<Double>) {
        guard image.height > 0 else { return }
        let height = rect.height
        let width = height * Double(image.width) / Double(image.height)
        guard width > 1 else { return }
        let resolved = context.resolve(Image(decorative: image, scale: displayScale))
        // From the first tile in sight, not from the clip's start.
        let first = max(0, ((visible.lowerBound - rect.minX) / width).rounded(.down))
        var x = rect.minX + first * width
        let end = min(rect.maxX, visible.upperBound)
        context.opacity = 0.85
        while x < end {
            context.draw(resolved, in: CGRect(x: x, y: rect.minY, width: width, height: height))
            x += width
        }
        context.opacity = 1
        drawNameShade(in: rect, context: &context)
    }

    /// A shade under the name, so it can be read over any picture.
    private func drawNameShade(in rect: CGRect, context: inout GraphicsContext) {
        let shade = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 18)
        context.fill(Path(shade), with: .linearGradient(
            Gradient(colors: [.black.opacity(0.45), .clear]),
            startPoint: CGPoint(x: 0, y: shade.minY), endPoint: CGPoint(x: 0, y: shade.maxY)
        ))
    }

    /// A clip's sound fading in and out, as shade over the corners it fades
    /// across.
    private func drawFades(of clip: Clip, in rect: CGRect, context: inout GraphicsContext) {
        let fadeIn = min(clip.audioFadeIn.seconds * layout.pointsPerSecond, rect.width)
        let fadeOut = min(clip.audioFadeOut.seconds * layout.pointsPerSecond, rect.width)
        guard fadeIn > 0 || fadeOut > 0 else { return }
        var shade = Path()
        if fadeIn > 0 {
            shade.move(to: CGPoint(x: rect.minX, y: rect.minY))
            shade.addLine(to: CGPoint(x: rect.minX + fadeIn, y: rect.minY))
            shade.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            shade.closeSubpath()
        }
        if fadeOut > 0 {
            shade.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            shade.addLine(to: CGPoint(x: rect.maxX - fadeOut, y: rect.minY))
            shade.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            shade.closeSubpath()
        }
        context.fill(shade, with: .color(.black.opacity(0.35)))
        var line = Path()
        if fadeIn > 0 {
            line.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            line.addLine(to: CGPoint(x: rect.minX + fadeIn, y: rect.minY))
        }
        if fadeOut > 0 {
            line.move(to: CGPoint(x: rect.maxX - fadeOut, y: rect.minY))
            line.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
        context.stroke(line, with: .color(.white.opacity(0.8)), lineWidth: 1)
    }

    /// The clip's sound, as a bar for each point across it: over the whole
    /// clip on an audio track, or along the bottom of a video's picture.
    private func drawWaveform(
        _ peaks: WaveformPeaks, of clip: Clip, in rect: CGRect, context: inout GraphicsContext,
        visible: ClosedRange<Double>, onPicture: Bool
    ) {
        let band = onPicture ? CGRect(x: rect.minX, y: rect.maxY - 14, width: rect.width, height: 14) : rect.insetBy(dx: 0, dy: 3)
        let left = max(rect.minX, visible.lowerBound)
        let end = min(rect.maxX, visible.upperBound)
        guard end > left else { return }
        // A bar for each point in sight, each the loudest of the media it
        // covers, so nothing is lost however far out the timeline is zoomed.
        let first = left.rounded(.down)
        let count = Int((end - first).rounded(.up))
        let start = first - rect.minX
        let heights: [Float]
        if clip.speedCurve == nil {
            let rate = clip.speed.rate
            let from = layout.seconds(atX: start) * rate, length = layout.seconds(atX: Double(count)) * rate
            let source = clip.sourceRange
            let range = CMTimeRange(
                start: CMTime(seconds: clip.isReversed ? source.end.seconds - from - length : source.start.seconds + from, preferredTimescale: 6000),
                duration: CMTime(seconds: length, preferredTimescale: 6000)
            )
            let forwards = peaks.peaks(in: range, count: count)
            heights = clip.isReversed ? forwards.reversed() : forwards
        } else {
            let times = (0...count).map {
                clip.sourceTime(clip.timelineStart + CMTime(seconds: layout.seconds(atX: start + Double($0)), preferredTimescale: 6000))
            }
            heights = zip(times, times.dropFirst()).map { peaks.peaks(in: CMTimeRange(start: min($0, $1), end: max($0, $1)), count: 1)[0] }
        }
        var bars = Path()
        for (index, peak) in heights.enumerated() {
            let height = Double(peak) * band.height
            let x = first + Double(index)
            bars.addRect(CGRect(x: x, y: onPicture ? band.maxY - height : band.midY - height / 2, width: 1, height: max(height, 0.5)))
        }
        context.fill(bars, with: .color(.white.opacity(onPicture ? 0.6 : 0.75)))
    }

    /// A bright frame round a selected clip, with a handle at each end to
    /// trim it by.
    private func drawSelection(_ rect: CGRect, in context: inout GraphicsContext) {
        let frame = RoundedRectangle(cornerRadius: 5).path(in: rect.insetBy(dx: 1, dy: 1))
        context.stroke(frame, with: .color(.yellow), lineWidth: 2.5)
        let width = min(Self.handleWidth, rect.width / 3)
        guard width >= 3 else { return }
        for edge in [rect.minX, rect.maxX - width] {
            let handle = CGRect(x: edge, y: rect.minY, width: width, height: rect.height)
            let corners = edge == rect.minX
                ? RectangleCornerRadii(topLeading: 5, bottomLeading: 5)
                : RectangleCornerRadii(bottomTrailing: 5, topTrailing: 5)
            context.fill(UnevenRoundedRectangle(cornerRadii: corners).path(in: handle), with: .color(.yellow))
            var grip = Path()
            grip.move(to: CGPoint(x: handle.midX, y: handle.midY - 7))
            grip.addLine(to: CGPoint(x: handle.midX, y: handle.midY + 7))
            context.stroke(grip, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }

    // MARK: - Ruler

    /// The gaps between the ruler's labelled marks it can choose from, in
    /// frames below a second and seconds above.
    private static let frameSteps: [Int64] = [1, 2, 5, 10]
    private static let secondSteps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
    private static let minimumLabelSpacing = 64.0

    /// The gap between labelled marks: the least that keeps their labels
    /// apart at this zoom.
    private var rulerStep: Double {
        let frame = frames.frameDuration.seconds
        let steps = Self.frameSteps.map { Double($0) * frame } + Self.secondSteps
        return steps.first { $0 * layout.pointsPerSecond >= Self.minimumLabelSpacing } ?? Self.secondSteps.last!
    }

    private func drawRuler(in context: inout GraphicsContext, visible: ClosedRange<Double>) {
        let height = TimelineLayout.rulerHeight
        let background = CGRect(x: visible.lowerBound, y: 0, width: visible.upperBound - visible.lowerBound, height: height)
        context.fill(Path(background), with: .style(.background.secondary))

        let step = rulerStep
        let spacing = step * layout.pointsPerSecond
        // Minor marks between the labelled ones, if there's room for them.
        let divisions = spacing >= 120 ? 5.0 : 2.0
        var ticks = Path()
        var index = (layout.seconds(atX: visible.lowerBound) / step).rounded(.down)
        while index * spacing <= visible.upperBound {
            let x = index * spacing
            ticks.move(to: CGPoint(x: x, y: height))
            ticks.addLine(to: CGPoint(x: x, y: height * 0.4))
            for minor in 1..<Int(divisions) {
                let minorX = x + spacing * Double(minor) / divisions
                ticks.move(to: CGPoint(x: minorX, y: height))
                ticks.addLine(to: CGPoint(x: minorX, y: height * 0.75))
            }
            let label = Text(verbatim: rulerLabel(seconds: index * step, step: step))
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.secondary)
            context.draw(label, at: CGPoint(x: x + 3, y: 2), anchor: .topLeading)
            index += 1
        }
        context.stroke(ticks, with: .style(.secondary), lineWidth: 0.5)
        var bottom = Path()
        bottom.move(to: CGPoint(x: visible.lowerBound, y: height - 0.25))
        bottom.addLine(to: CGPoint(x: visible.upperBound, y: height - 0.25))
        context.stroke(bottom, with: .style(.separator), lineWidth: 0.5)
    }

    /// `m:ss`, or `h:mm:ss` past an hour, with the frame as `:ff` when the
    /// marks are closer than a second.
    private func rulerLabel(seconds: Double, step: Double) -> String {
        let time = CMTime(seconds: seconds, preferredTimescale: 6000)
        let frame = frames.frame(at: time + CMTime(value: 1, timescale: 6000))
        let rate = frames.timecodeRate
        let whole = frame / rate
        let base = whole >= 3600
            ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
        return step < 1 ? base + String(format: ":%02d", frame % rate) : base
    }

    // MARK: - Marks

    /// Markers, the range marked in and out, and the line a drag has snapped
    /// to.
    private func drawMarks(in context: inout GraphicsContext, visible: ClosedRange<Double>) {
        let ruler = TimelineLayout.rulerHeight
        let bottom = layout.height

        if markedIn != nil || markedOut != nil {
            let start = markedIn.map(layout.x) ?? visible.lowerBound
            let end = markedOut.map(layout.x) ?? visible.upperBound
            if end > start {
                context.fill(Path(CGRect(x: start, y: 0, width: end - start, height: ruler)),
                             with: .color(.accentColor.opacity(0.22)))
            }
            for (x, isIn) in [(markedIn.map(layout.x), true), (markedOut.map(layout.x), false)] {
                guard let x else { continue }
                var bracket = Path()
                let tick = isIn ? 5.0 : -5.0
                bracket.move(to: CGPoint(x: x + tick, y: 1))
                bracket.addLine(to: CGPoint(x: x, y: 1))
                bracket.addLine(to: CGPoint(x: x, y: ruler - 1))
                bracket.addLine(to: CGPoint(x: x + tick, y: ruler - 1))
                context.stroke(bracket, with: .color(.accentColor), lineWidth: 1.5)
            }
        }

        for marker in markers {
            let x = layout.x(marker.time)
            guard visible.contains(x) else { continue }
            let color = marker.color.color
            let isSelected = marker.id == selectedMarker
            var line = Path()
            line.move(to: CGPoint(x: x, y: ruler))
            line.addLine(to: CGPoint(x: x, y: bottom))
            context.stroke(line, with: .color(color.opacity(isSelected ? 0.8 : 0.35)), lineWidth: isSelected ? 1.5 : 1)
            let size = isSelected ? 7.0 : 5.0
            var pin = Path()
            pin.move(to: CGPoint(x: x - size, y: ruler - 2 - size * 1.6))
            pin.addLine(to: CGPoint(x: x + size, y: ruler - 2 - size * 1.6))
            pin.addLine(to: CGPoint(x: x, y: ruler - 2))
            pin.closeSubpath()
            context.fill(pin, with: .color(color))
            if isSelected { context.stroke(pin, with: .color(.primary), lineWidth: 1) }
            if !marker.name.isEmpty, layout.pointsPerSecond > 0 {
                let label = Text(verbatim: marker.name).font(.system(size: 9, weight: .semibold)).foregroundStyle(color)
                context.draw(label, at: CGPoint(x: x + size + 2, y: ruler - 2), anchor: .bottomLeading)
            }
        }

        if let snapTime {
            let x = layout.x(snapTime)
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: bottom))
            context.stroke(line, with: .color(.yellow), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        }
    }
}

private extension Clip {
    /// Signs of a clip that doesn't play its media steadily forwards.
    var retimingSymbols: [String] {
        if freezeTime != nil { return ["snowflake"] }
        return (isReversed ? ["backward.fill"] : []) + (speedCurve != nil ? ["point.topleft.down.to.point.bottomright.curvepath"] : [])
    }
}
