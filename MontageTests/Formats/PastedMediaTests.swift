import Foundation
import MontageEngine
import MontageFormats
import Testing

struct PastedMediaTests {
    @Test func aDifferentFileOfTheSameNameIsntTheOneCopied() throws {
        let folder = URL.temporaryDirectory.appending(path: "PastedMediaTests \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ contents: String) throws -> URL {
            let url = folder.appending(path: name)
            try Data(contents.utf8).write(to: url)
            return url
        }
        let here = try file("Here.mov", "first"), copy = try file("Copy.mov", "first"), other = try file("Other.mov", "other")
        let item = MediaItem(name: "Clip.mov", kind: .video, location: .package(path: "Media/Clip.mov"), metadata: MediaMetadata())
        let resolver = MediaResolver { _ in here }
        #expect(resolver.hasFile(for: item, copiedFrom: here))
        #expect(resolver.hasFile(for: item, copiedFrom: copy))
        #expect(!resolver.hasFile(for: item, copiedFrom: other))
        #expect(resolver.hasFile(for: item, copiedFrom: folder.appending(path: "Gone.mov")))
        #expect(!MediaResolver { _ in nil }.hasFile(for: item, copiedFrom: here))
    }
}
