import AVFoundation
import CoreMedia
@testable import MontageEngine
import Testing

struct MediaCacheTests {
    private func movies(_ count: Int) async throws -> (directory: URL, items: [MediaItem]) {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var items: [MediaItem] = []
        for index in 0..<count {
            let name = "\(index).mov"
            try await TestMovie.write(to: directory.appending(path: name), width: 64, height: 64)
            items.append(MediaItem(name: name, kind: .video, location: .package(path: name), metadata: MediaMetadata(
                duration: CMTime(value: 1, timescale: 1), naturalSize: CGSize(width: 64, height: 64), nominalFrameRate: 30
            )))
        }
        return (directory, items)
    }

    private func project(_ items: [MediaItem]) -> Project {
        let clips = items.enumerated().map { index, item in
            Clip(mediaID: item.id, sourceRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
                 timelineStart: CMTime(value: Int64(index), timescale: 1))
        }
        return Project(media: items, tracks: [Track(kind: .video, clips: clips)])
    }

    @Test func buildsUseMediaOpenedBeforeAndLetGoOfWhatTheyDont() async throws {
        let (directory, items) = try await movies(3)
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = MediaResolver { item in
            guard case .package(let path) = item.location else { return nil }
            return directory.appending(path: path)
        }
        let cache = MediaCache()
        var builder = CompositionBuilder(project: project(items), mediaResolver: resolver)
        builder.mediaCache = cache
        let first = try await builder.build()
        #expect(first.skippedClips.isEmpty)
        #expect(cache.count == 3)

        // With the files spoilt, only the cache can place the clips.
        for item in items { try Data("not a movie".utf8).write(to: directory.appending(path: item.name)) }
        let second = try await builder.build()
        #expect(second.skippedClips.isEmpty)
        #expect(second.duration == first.duration)

        builder.project = project(Array(items.prefix(1)))
        _ = try await builder.build()
        #expect(cache.count == 1)

        cache.removeAll()
        let afterEmptying = try await builder.build()
        #expect(afterEmptying.skippedClips.map(\.reason) == [.unreadable])
    }
}
