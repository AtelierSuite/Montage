import CoreGraphics
import CoreMedia
import MontageEngine

/// A frame of a video, as a tile of a clip's filmstrip shows it.
struct StripFrame: Hashable, Sendable {
    var mediaID: MediaItem.ID
    var time: CMTime
}

/// Where the frames of a video clip's filmstrip go, each tile as wide as
/// the media's poster frame is at the lane's height.
enum TimelineFilmstrip {
    struct Tile {
        var rect: CGRect
        var frame: StripFrame
    }

    static func tiles(of clip: Clip, mediaID: MediaItem.ID, in rect: CGRect, poster: CGImage, visible: ClosedRange<Double>) -> [Tile] {
        guard poster.height > 0, rect.width > 0 else { return [] }
        let width = rect.height * Double(poster.width) / Double(poster.height)
        guard width > 1, visible.upperBound > rect.minX, visible.lowerBound < rect.maxX else { return [] }
        let inClip = CGFloat(max(0, visible.lowerBound - rect.minX))...CGFloat(max(0, visible.upperBound - rect.minX))
        let isSteady = clip.freezeTime == nil && clip.speedCurve == nil && !clip.isReversed
        return ThumbnailStrip.tiles(
            for: clip.sourceRange, clipWidth: rect.width, tileWidth: width, visible: inClip,
            time: isSteady ? nil : { clip.shownFrameTime(clip.timelineStart + CMTimeMultiplyByFloat64(clip.duration, multiplier: $0)).seconds }
        ).map { tile in
            Tile(
                rect: CGRect(x: rect.minX + tile.x, y: rect.minY, width: width, height: rect.height),
                frame: StripFrame(mediaID: mediaID, time: tile.time)
            )
        }
    }
}
