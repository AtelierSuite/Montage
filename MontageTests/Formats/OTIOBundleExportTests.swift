import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// Archives and OpenTimelineIO bundles written and read back.
struct OTIOBundleExportTests {
    @Test func writesArchivesThatReadBack() throws {
        let folder = try TestZip.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let large = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let source = folder.appending(path: "source.bin")
        try large.write(to: source)
        let url = folder.appending(path: "out.zip")
        let writer = try ZipWriter(url: url)
        try writer.add(Data("hello".utf8), at: "a.txt")
        try writer.add(contentsOf: source, at: "media/ビデオ.bin")
        try writer.add(Data(), at: "empty")
        try writer.finish()

        let archive = try ZipArchive(url: url)
        #expect(archive.entries.map(\.path) == ["a.txt", "media/ビデオ.bin", "empty"])
        #expect(try archive.data(for: archive.entries[0], limit: 100) == Data("hello".utf8))
        #expect(try archive.data(for: archive.entries[1], limit: 4_000_000) == large)
        #expect(try archive.data(for: archive.entries[2], limit: 100).isEmpty)
        let check = Process()
        check.executableURL = URL(filePath: "/usr/bin/unzip")
        check.arguments = ["-tq", url.path]
        check.standardOutput = FileHandle.nullDevice
        try check.run()
        check.waitUntilExit()
        #expect(check.terminationStatus == 0)
    }

    @Test func bundlesCarryTheirMedia() async throws {
        let folder = try TestZip.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = folder.appending(path: "one.mov"), two = folder.appending(path: "two.mov")
        try await TestMovie.write(to: one, width: 320, height: 180)
        try await TestMovie.write(to: two, width: 320, height: 180)
        let probed = try await MediaProbe.probe(one)
        // Two files of one name, one missing, and one the timeline doesn't use.
        let items = ["Clip #1.mov", "clip #1.mov", "Gone.mov", "Unused.mov"].map {
            MediaItem(name: $0, kind: .video, location: .package(path: "Media/\($0)"), metadata: probed.metadata)
        }
        let files = [items[0].id: one, items[1].id: two, items[3].id: one]
        let resolver = MediaResolver { files[$0.id] }
        let length = probed.metadata.duration
        var clips = items.prefix(3).enumerated().map { index, item in
            Clip(mediaID: item.id, sourceRange: CMTimeRange(start: .zero, duration: length),
                 timelineStart: CMTimeMultiply(length, multiplier: Int32(index)))
        }
        clips[0].opacity = Animatable(0.5)
        let project = Project(media: items, tracks: [Track(kind: .video, clips: clips)])
        let url = folder.appending(path: "Bundle.otioz")
        try await ProjectInterchange.writeOTIOBundle(for: project, named: "Bundle", mediaResolver: resolver, to: url)

        #expect(try ZipArchive(url: url).entries.map(\.path) == ["version.txt", "content.otio", "media/Clip #1.mov", "media/clip #1 2.mov"])
        try FileManager.default.removeItem(at: one)
        try FileManager.default.removeItem(at: two)
        let store = PackageMediaStore()
        let imported = try await ProjectInterchange.importOTIOBundle(at: url, into: store)
        #expect(imported.project.tracks.first?.clips.count == 3)
        #expect(imported.project.tracks.first?.clips.first?.opacity.value == 0.5)
        #expect(imported.report.items(in: .missingMedia).count == 1)
    }
}
