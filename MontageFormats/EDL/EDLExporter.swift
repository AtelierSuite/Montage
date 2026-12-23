import CoreMedia
import Foundation
import MontageEngine

/// Writes a project as a CMX 3600 edit decision list.
///
/// An EDL has one video track and, strictly, two audio channels, so only
/// the first video track that isn't hidden goes out, with the sound of its
/// clips that play it on the first channel ("B" events), and the first
/// audio track that isn't muted on the second. With no sound on the video
/// track, the first two audio tracks take both channels. Everything else is
/// left out, as are text and shapes, which have no file to point to:
/// `ExportAudit` reports them.
///
/// A dissolve is written as CMX has it: the clip before it ends where it
/// starts, and the event into the next clip is a pair of lines, a cut to
/// the outgoing clip and a dissolve from it.
///
/// Each event's file is named in `* FROM CLIP NAME:` and `* SOURCE FILE:`
/// comments, as Premiere Pro and Resolve write them, under the reel "AX".
/// Record timecode starts at 01:00:00:00, and source timecode is the
/// media's own: the time into it, after the timecode it starts at, if it
/// has one. Markers go out as `* LOC:` comments.
struct EDLExporter {
    let project: Project
    let name: String
    let mediaResolver: MediaResolver

    private var rate: EDLRate { EDLRate(frameDuration: project.settings.frameDuration) }
    private var isDropFrame: Bool { rate.canDropFrames }

    /// An event line and the comments under it.
    private struct Event {
        var recordIn: Int
        var recordOut: Int
        var sourceIn: Int
        var track: String
        var isVideo: Bool
        var clipName: String
        var sourceFile: String
        /// The media's speed in frames a second, for an M2 line, where it
        /// isn't its own.
        var speed: Double?
        var dissolve: Dissolve?
        var locators: [String] = []
    }

    /// The outgoing side of a dissolve into an event.
    private struct Dissolve {
        var style: TransitionStyle
        /// How the event's edit is written: a wipe by its SMPTE code, or
        /// anything else as a dissolve, with its name in the effect name.
        var edit: String { style.wipeCode.map { String(format: "W%03d", $0.code) } ?? "D" }
        var frames: Int
        var sourceIn: Int
        var clipName: String
        var sourceFile: String
    }

    /// Where each track goes: the video track, with whether its sound goes
    /// out with it, and each audio track's channel.
    private struct Layout {
        var video: Track?
        var videoHasSound: Bool
        var audio: [(track: Track, channel: Int)]
    }

    private static func layout(of project: Project) -> Layout {
        let video = project.tracks.first { $0.kind == .video && !$0.isHidden }
        let videoHasSound = video.map { !$0.isMuted } == true && video?.clips.contains { clip in
            guard case .media(let id) = clip.content, let item = project.mediaItem(id: id) else { return false }
            return item.kind != .image && item.metadata.hasAudio && !clip.isAudioDetached
        } ?? false
        let channels = videoHasSound ? [2] : [1, 2]
        let audio = zip(project.tracks.filter { $0.kind == .audio && !$0.isMuted }, channels).map { (track: $0, channel: $1) }
        return Layout(video: video, videoHasSound: videoHasSound, audio: audio)
    }

    /// The tracks an EDL has room for.
    static func placement(in project: Project) -> (kept: Set<Track.ID>, videoHasSound: Bool) {
        let layout = layout(of: project)
        return (Set(([layout.video].compactMap { $0 } + layout.audio.map(\.track)).map(\.id)), layout.videoHasSound)
    }

    func document() -> Data {
        let layout = Self.layout(of: project)
        let hour = EDLTimecode(hours: 1, minutes: 0, seconds: 0, frames: 0).frameCount(at: rate, dropFrame: isDropFrame)
        var events: [Event] = []
        if let video = layout.video {
            let dissolves = dissolves(on: video)
            for clip in video.clips {
                guard let item = project.mediaItem(id: clip.mediaID) else { continue }
                let playsSound = layout.videoHasSound && item.kind != .image && item.metadata.hasAudio && !clip.isAudioDetached
                if let event = event(for: clip, item: item, track: playsSound ? "B" : "V", isVideo: true, hour: hour,
                                     into: dissolves[clip.id], outOf: dissolves.values.first { $0.outgoing.id == clip.id }) {
                    events.append(event)
                }
            }
        }
        for (track, channel) in layout.audio {
            let dissolves = dissolves(on: track)
            for clip in track.clips {
                guard let item = project.mediaItem(id: clip.mediaID), item.kind != .image,
                      let event = event(for: clip, item: item, track: channel == 1 ? "A" : "A\(channel)", isVideo: false, hour: hour,
                                        into: dissolves[clip.id], outOf: dissolves.values.first { $0.outgoing.id == clip.id })
                else { continue }
                events.append(event)
            }
        }
        events.sort { ($0.recordIn, $0.isVideo ? 0 : 1) < ($1.recordIn, $1.isVideo ? 0 : 1) }
        placeMarkers(in: &events, hour: hour)

        var lines = ["TITLE: \(Self.oneLine(name))", "FCM: \(isDropFrame ? "DROP FRAME" : "NON-DROP FRAME")", ""]
        let width = max(3, String(events.count).count)
        for (index, event) in events.enumerated() {
            let number = String(index + 1)
            let line = { (edit: String, length: String, sourceIn: Int, sourceOut: Int, recordIn: Int, recordOut: Int) in
                [
                    String(repeating: "0", count: width - number.count) + number, "",
                    Self.padded("AX", 8), Self.padded(event.track, 5), Self.padded(edit, 4), length,
                    self.timecode(sourceIn), self.timecode(sourceOut), self.timecode(recordIn), self.timecode(recordOut),
                ].joined(separator: " ")
            }
            if let dissolve = event.dissolve {
                lines.append(line("C", "   ", dissolve.sourceIn, dissolve.sourceIn, event.recordIn, event.recordIn))
            }
            let length = event.dissolve.map { String(format: "%03d", $0.frames) } ?? "   "
            lines.append(line(event.dissolve?.edit ?? "C", length, event.sourceIn,
                              event.sourceIn + event.recordOut - event.recordIn, event.recordIn, event.recordOut))
            if let speed = event.speed {
                lines.append("M2   \(Self.padded("AX", 8)) \(String(format: "%05.1f", speed))                \(timecode(event.sourceIn))")
            }
            if let dissolve = event.dissolve {
                lines.append("* EFFECT NAME: \(dissolve.style.name.uppercased())")
                lines.append("* FROM CLIP NAME: \(dissolve.clipName)")
                lines.append("* TO CLIP NAME: \(event.clipName)")
                lines.append("* SOURCE FILE: \(dissolve.sourceFile)")
            } else {
                lines.append("* FROM CLIP NAME: \(event.clipName)")
            }
            lines.append("* SOURCE FILE: \(event.sourceFile)")
            lines += event.locators
            lines.append("")
        }
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    /// The dissolves on a track between clips that both go out, by their
    /// incoming clip.
    private func dissolves(on track: Track) -> [Clip.ID: PlacedTransition] {
        let written = project.placedTransitions(on: track).filter {
            project.mediaItem(id: $0.outgoing.mediaID) != nil && project.mediaItem(id: $0.incoming.mediaID) != nil
        }
        return Dictionary(written.map { ($0.incoming.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// A clip's event, from where the dissolve into it starts, if there's
    /// one, to where the dissolve out of it does.
    private func event(
        for clip: Clip, item: MediaItem, track: String, isVideo: Bool, hour: Int, into: PlacedTransition?, outOf: PlacedTransition?
    ) -> Event? {
        let start = clip.timelineStart - (into?.beforeCut ?? .zero)
        let recordIn = rate.frames(start)
        let recordOut = rate.frames(clip.timelineRange.end - (outOf?.beforeCut ?? .zero))
        guard recordOut > recordIn else { return nil }
        // At another speed the source points still span the record's
        // length, as CMX has them, and an M2 line gives the speed: none for
        // a freeze, and below that backwards. It has no ramps.
        var speed: Double?
        if clip.content.hasSourceTime, clip.freezeTime != nil {
            speed = 0
        } else if clip.content.hasSourceTime, clip.isReversed || !clip.speed.isNormal {
            speed = Double(rate.timecodeBase) * clip.speed.rate * (clip.isReversed ? -1 : 1)
        }
        var event = Event(
            recordIn: hour + recordIn, recordOut: hour + recordOut, sourceIn: sourceFrame(of: clip, item: item, from: start, to: clip.timelineRange.end - (outOf?.beforeCut ?? .zero)),
            track: track, isVideo: isVideo, clipName: Self.oneLine(item.name), sourceFile: Self.oneLine(sourceFile(for: item)),
            speed: speed
        )
        if let into, let outgoing = project.mediaItem(id: into.outgoing.mediaID) {
            event.dissolve = Dissolve(
                style: TransitionStyle(into.transition),
                frames: rate.frames(into.cut + into.afterCut) - recordIn, sourceIn: sourceFrame(of: into.outgoing, item: outgoing, from: start, to: into.cut + into.afterCut),
                clipName: Self.oneLine(outgoing.name), sourceFile: Self.oneLine(sourceFile(for: outgoing))
            )
        }
        return event
    }

    /// The earliest source frame a clip plays between two times on the
    /// timeline, which may be in the handles before and after it.
    private func sourceFrame(of clip: Clip, item: MediaItem, from start: CMTime, to end: CMTime) -> Int {
        guard clip.content.hasSourceTime else { return 0 }
        let media = if let freezeTime = clip.freezeTime {
            freezeTime
        } else if clip.isReversed {
            clip.sourceRange.end - clip.speed.mediaDuration(ofTimeline: end - clip.timelineStart)
        } else {
            clip.sourceRange.start + clip.speed.mediaDuration(ofTimeline: start - clip.timelineStart)
        }
        return max(0, rate.frames(media)) + sourceStart(of: item)
    }

    /// The timecode the media starts at, in frames, as its source points
    /// are counted from it.
    private func sourceStart(of item: MediaItem) -> Int {
        // Clips still in timecode, of a file not yet found, are counted from it already.
        guard item.sourceTimecode == nil, let timecode = item.metadata.timecode else { return 0 }
        return timecode.frameCount(at: rate, dropFrame: isDropFrame)
    }

    /// Where the media's file is, for the editor reading the list to find
    /// it: its path, or its name where it has none.
    private func sourceFile(for item: MediaItem) -> String {
        guard let url = mediaResolver.url(for: item) else { return item.name }
        return url.isFileURL ? url.path : url.absoluteString
    }

    /// Each marker, under the event it falls in, the video's first; one
    /// before every event goes under the first.
    private func placeMarkers(in events: inout [Event], hour: Int) {
        guard !events.isEmpty else { return }
        for marker in project.markers {
            let frame = hour + rate.frames(marker.time)
            let index = events.firstIndex { $0.isVideo && $0.recordIn <= frame && frame < $0.recordOut }
                ?? events.firstIndex { $0.recordIn <= frame && frame < $0.recordOut }
                ?? events.lastIndex { $0.recordIn <= frame }
                ?? 0
            let name = Self.oneLine(marker.name)
            events[index].locators.append("* LOC: \(timecode(frame)) RED     \(name)".trimmingCharacters(in: .whitespaces))
        }
    }

    private func timecode(_ frames: Int) -> String {
        EDLTimecode(frameCount: frames, rate: rate, dropFrame: isDropFrame).string(dropFrame: isDropFrame)
    }

    private static func padded(_ string: String, _ width: Int) -> String {
        string.count >= width ? string : string + String(repeating: " ", count: width - string.count)
    }

    /// Text on one line, as each of an EDL's has to be.
    private static func oneLine(_ string: String) -> String {
        string.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
