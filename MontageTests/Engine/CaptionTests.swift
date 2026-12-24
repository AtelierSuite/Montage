@preconcurrency import AVFoundation
import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

struct CaptionTests {
    private func range(_ start: Int64, _ duration: Int64) -> CMTimeRange {
        CMTimeRange(start: CMTime(value: start, timescale: 1), duration: CMTime(value: duration, timescale: 1))
    }

    private func caption(_ start: Int64, _ duration: Int64, _ text: String = "Words") -> Caption {
        Caption(timelineRange: range(start, duration), text: text)
    }

    @Test func keepsCaptionsInOrderWithoutOverlaps() {
        var track = CaptionTrack(captions: [caption(5, 2), caption(0, 6), caption(9, 0)])
        #expect(track.captions.map(\.timelineRange) == [range(0, 5), range(5, 2)])
        track.insert([caption(5, 1, "New")])
        #expect(track.captions.map(\.text) == ["Words", "New"])
        #expect(track.caption(at: CMTime(value: 5, timescale: 1))?.text == "New")
        #expect(track.caption(at: CMTime(value: 6, timescale: 1)) == nil)
    }

    @Test func movesAndTrimsStopAtNeighbours() {
        let frame = CMTime(value: 1, timescale: 30)
        var track = CaptionTrack(captions: [caption(0, 2), caption(3, 2), caption(8, 2)])
        let id = track.captions[1].id
        track.setRange(range(7, 2), of: id, minimum: frame)
        #expect(track.captions[1].timelineRange == range(6, 2))
        track.setRange(range(1, 7), of: id, minimum: frame)
        #expect(track.captions[1].timelineRange == range(2, 6))
        track.setRange(CMTimeRange(start: CMTime(value: 2, timescale: 1), duration: .zero), of: id, minimum: frame)
        #expect(track.captions[1].timelineRange.duration == frame)
    }

    @Test func takingOutTimeMovesCaptionsAlong() {
        func caption(_ start: Double, _ end: Double, _ text: String) -> Caption {
            Caption(timelineRange: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                               end: CMTime(seconds: end, preferredTimescale: 600)), text: text)
        }
        var project = Project()
        project.captions.insert([caption(0, 3, "Before"), caption(3, 4, "In it"), caption(4, 6, "Reaching out"), caption(7, 8, "After")])
        project.removeRange(CMTimeRange(start: CMTime(value: 2, timescale: 1), end: CMTime(value: 5, timescale: 1)), ripple: true)
        #expect(project.captions.captions.map(\.text) == ["Before", "Reaching out", "After"])
        #expect(project.captions.captions.map(\.timelineRange.start.seconds) == [0, 2, 4])
        #expect(project.captions.captions.map(\.timelineRange.end.seconds) == [2, 3, 5])
    }

    @Test func savesCaptionsOnlyOnceThereAreAny() throws {
        var project = Project()
        #expect(!String(decoding: try JSONEncoder().encode(project), as: UTF8.self).contains("captions"))
        project.captions = CaptionTrack(captions: [caption(1, 2, "Hi")], position: CGPoint(x: 0.5, y: 0.1), isHidden: true)
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project)) == project)
    }

    @Test func captionsDontRebuildTheComposition() {
        var project = Project()
        project.tracks = [Track(kind: .video, clips: [Clip(content: .text(TextContent("A")), sourceRange: range(0, 4))])]
        var changed = project
        changed.captions.insert([caption(1, 2)])
        #expect(!PlaybackController.needsRebuild(from: project, to: changed))
    }

    @Test func subtitlesFillTheTrack() {
        let samples = SubtitleTrack.samples(of: [caption(0, 3, "A"), caption(4, 2, "B"), caption(6, 9, "C")], in: range(1, 6))
        #expect(samples == [
            .init(range: range(1, 2), text: "A"), .init(range: range(3, 1), text: ""), .init(range: range(4, 2), text: "B"),
            .init(range: range(6, 1), text: "C"),
        ])
        #expect(SubtitleTrack.data(for: "é") == Data([0, 2, 0xC3, 0xA9]))
    }

    private func project() -> Project {
        let shape = Clip(content: .shape(ShapeContent()), sourceRange: range(0, 3))
        var project = Project(settings: ProjectSettings(renderSize: CGSize(width: 320, height: 180)))
        project.tracks = [Track(kind: .video, clips: [shape])]
        var style = TextStyle(fontSize: 40)
        style.background = TextBackground(isEnabled: true, color: RGBAColor(red: 1, green: 0, blue: 0), padding: 20)
        project.captions = CaptionTrack(captions: [caption(1, 1, "Hello")], style: style, position: CGPoint(x: 0.5, y: 0.85))
        return project
    }

    private func export(_ settings: ExportSettings) async throws -> URL {
        var project = project()
        project.captions.isHidden = settings.captions != .burnedIn
        let built = try await CompositionBuilder.forExport(project: project, mediaResolver: MediaResolver { _ in nil }).build()
        var source = RenderSource(built)
        if settings.captions == .track { source.subtitles = project.captions.captions }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try await Exporter().export(source, settings: settings, to: url)
        return url
    }

    /// How red the middle of the caption's box is, at a time.
    private func redness(of url: URL, at seconds: Double) async throws -> Bool {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Just inside the box's leading edge, clear of the words.
        context.draw(image, in: CGRect(x: -100, y: -27, width: 320, height: 180))
        return pixel[0] > 150 && pixel[1] < 90 && pixel[2] < 90
    }

    @Test func burnsCaptionsIn() async throws {
        let url = try await export(ExportSettings())
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await !redness(of: url, at: 0.5))
        #expect(try await redness(of: url, at: 1.5))
        #expect(try await !redness(of: url, at: 2.5))
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .subtitle).isEmpty)
    }

    @Test func writesASubtitleTrack() async throws {
        let url = try await export(ExportSettings(captions: .track))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await !redness(of: url, at: 1.5))
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .subtitle).first)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        #expect(!group.options.isEmpty)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var found: [(CMTime, String)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let bytes = try sample.dataBuffer?.dataBytes(), bytes.count > 2 else { continue }
            found.append((sample.presentationTimeStamp, String(decoding: bytes.dropFirst(2).prefix(Int(bytes[1])), as: UTF8.self)))
        }
        #expect(found.map(\.1) == ["Hello"])
        #expect(found.first?.0.seconds == 1)
    }

    @Test func aviHasNoSubtitleTrack() {
        var settings = ExportSettings(captions: .track)
        settings.format = .avi
        #expect(settings.captions == .burnedIn)
    }
}
