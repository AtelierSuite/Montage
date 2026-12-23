import CoreGraphics
import CoreMedia
import Foundation

extension ProjectSettings {
    /// The frame rates a project can be set to, with the exact length of
    /// their frames.
    public static let frameRates: [(rate: Double, frameDuration: CMTime)] = [
        (23.976, CMTime(value: 1001, timescale: 24000)), (24, CMTime(value: 1, timescale: 24)),
        (25, CMTime(value: 1, timescale: 25)), (29.97, CMTime(value: 1001, timescale: 30000)),
        (30, CMTime(value: 1, timescale: 30)), (50, CMTime(value: 1, timescale: 50)),
        (59.94, CMTime(value: 1001, timescale: 60000)), (60, CMTime(value: 1, timescale: 60)),
    ]

    /// The length of a frame at the listed rate nearest a rate.
    public static func frameDuration(nearestRate rate: Double) -> CMTime {
        frameRates.min { abs($0.rate - rate) < abs($1.rate - rate) }?.frameDuration ?? CMTime(value: 1, timescale: 30)
    }

    /// Settings that match a video: its upright size, the listed frame rate
    /// nearest its own, and HLG if it's HDR. Nil for media that isn't video.
    public init?(matching item: MediaItem) {
        let size = item.metadata.presentationSize
        guard item.kind == .video, size.width > 0, size.height > 0, item.metadata.nominalFrameRate > 0 else { return nil }
        self.init(
            renderSize: size, frameDuration: Self.frameDuration(nearestRate: item.metadata.nominalFrameRate),
            colorSpace: item.metadata.isHDR ? .hlg : .rec709
        )
    }
}

extension Project {
    /// Changes the project's frame size and rate. Positions in the frame
    /// are fractions of it, so they stay where they are relative to it.
    /// At another rate, clips, keyframes, transitions, markers and captions
    /// move to the nearest frames of the new rate; clips that met still meet.
    public mutating func changeSettings(_ newSettings: ProjectSettings) {
        let oldFrameDuration = settings.frameDuration
        settings = newSettings
        guard newSettings.frameDuration != oldFrameDuration else { return }
        let grid = frames
        let minimum = minimumClipDuration
        for index in tracks.indices {
            tracks[index].updateEach { clip in
                let start = grid.nearest(clip.timelineStart)
                let duration = max(grid.nearest(clip.timelineRange.end) - start, minimum)
                clip.timelineStart = start
                clip.sourceRange = CMTimeRange(start: clip.sourceRange.start, duration: clip.speed.mediaDuration(ofTimeline: duration))
                clip.retimeKeyframes { grid.nearest($0) }
            }
        }
        for index in transitions.indices {
            transitions[index].beforeCut = grid.nearest(transitions[index].beforeCut)
            transitions[index].afterCut = grid.nearest(transitions[index].afterCut)
            if transitions[index].duration <= .zero { transitions[index].afterCut = minimum }
        }
        for index in markers.indices {
            markers[index].time = grid.nearest(markers[index].time)
        }
        var seen = Set<CMTime>()
        markers.removeAll { !seen.insert($0.time).inserted }
        captions.retime { grid.nearest($0) }
    }
}
