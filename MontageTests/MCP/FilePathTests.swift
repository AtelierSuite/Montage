import Foundation
import Testing

struct FilePathTests {
    @Test func followsSymlinksAndDotsToTheFileItself() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appending(path: "FilePath-\(UUID().uuidString)")
        defer { try? files.removeItem(at: base) }
        for folder in ["Work/Sub", "Work 2"] {
            try files.createDirectory(at: base.appending(path: folder), withIntermediateDirectories: true)
        }
        for file in ["Work/Sub/In.mov", "Work 2/Out.mov"] { try Data().write(to: base.appending(path: file)) }
        for (link, target) in [
            ("Work/Leak.mov", "Work 2/Out.mov"), ("Work/LeakFolder", "Work 2"), ("Work/Dangling.mov", "Work 2/New.mov"),
            ("Work/Alias.mov", "Work/Sub/In.mov"), ("Shortcut", "Work"),
        ] {
            try files.createSymbolicLink(at: base.appending(path: link), withDestinationURL: base.appending(path: target))
        }

        func name(_ path: String, in folder: String) -> String? {
            FilePath.resolved(base.path + "/" + path).flatMap {
                FilePath.isInside($0, folder: base.path + "/" + folder) ? ($0 as NSString).lastPathComponent : nil
            }
        }
        for path in ["Work/Sub/In.mov", "Work/Sub/../Sub/In.mov", "Work/Alias.mov", "Shortcut/Sub/In.mov"] {
            #expect(name(path, in: "Work") == "In.mov")
            #expect(name(path, in: "Shortcut") == "In.mov")
        }
        #expect(name("Work/Sub/New.mov", in: "Work") == "New.mov")
        #expect(name("Work", in: "Work") == "Work")
        #expect(name("Work/Sub/", in: "Work") == "Sub")
        for path in [
            "Work 2/Out.mov", "Work/../Work 2/Out.mov", "Work/Leak.mov", "Work/LeakFolder/Out.mov", "Work/LeakFolder/New.mov",
            "Work/Dangling.mov", "Work/Dangling.mov/", "Work/Dangling.mov//", "Work/Missing/New.mov", "Work/Missing/..", "Work 2",
        ] {
            #expect(name(path, in: "Work") == nil, "\(path)")
        }
        #expect(base.appending(path: "Work/Alias.mov").isSameFile(as: base.appending(path: "Shortcut/Sub/In.mov")))
        #expect(!base.appending(path: "Work/Alias.mov").isSameFile(as: base.appending(path: "Work 2/Out.mov")))
        #expect(!base.appending(path: "Nowhere").isSameFile(as: base.appending(path: "Nowhere")))
    }

    @Test func trimsSlashesAtTheEnd() {
        for (path, trimmed) in [("/a/b/", "/a/b"), ("/a//", "/a"), ("/a", "/a"), ("/", "/"), ("//", "/"), ("", "")] {
            #expect(FilePath.trimmed(path) == trimmed)
        }
    }

    @Test func tellsWhatIsInsideAPackage() {
        #expect(FilePath.isInsidePackage("/a/Film.montage/Media/In.mov", extension: "montage"))
        #expect(FilePath.isInsidePackage("/a/Film.MONTAGE/New.montage", extension: "montage"))
        #expect(!FilePath.isInsidePackage("/a/Film.montage", extension: "montage"))
        #expect(!FilePath.isInsidePackage("/a/montage/In.mov", extension: "montage"))
    }

    @MainActor @Test func reservesAPathForOneSaveAtATime() async throws {
        let saves = PathReservations()
        try await saves.reserving("/a/Café.montage") {
            await #expect(throws: ToolError.self) { try await saves.reserving("/A/Cafe\u{301}.montage") {} }
            try await saves.reserving("/a/Other.montage") {}
        }
        await #expect(throws: CancellationError.self) { try await saves.reserving("/a/Café.montage") { throw CancellationError() } }
        try await saves.reserving("/a/Café.montage") {}
    }

    @Test func takesOnlyFullPaths() throws {
        #expect(try FilePath.expanded("/a/b") == "/a/b")
        #expect(try FilePath.expanded("~/b").hasSuffix("/b"))
        #expect(try !FilePath.expanded("~/b").contains("~"))
        #expect(throws: ToolError.self) { try FilePath.expanded("a/b") }
    }
}
