import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

struct ProjectPackageTests {
    /// A folder of its own for each test, deleted after.
    private final class Scratch {
        let directory = URL.temporaryDirectory.appending(path: "MontageTests \(UUID().uuidString)", directoryHint: .isDirectory)
        init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: directory) }

        func file(_ name: String, bytes: Int = 64 * 1024) throws -> URL {
            let url = directory.appending(path: name)
            try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
            return url
        }
    }

    private func item(at path: String) -> MediaItem {
        MediaItem(name: "Clip.mov", kind: .video, location: .package(path: path),
                  metadata: MediaMetadata(duration: CMTime(value: 10, timescale: 1)))
    }

    private func write(_ wrapper: FileWrapper, to url: URL, original: URL? = nil) throws {
        try wrapper.write(to: url, options: .atomic, originalContentsURL: original)
    }

    @Test func savesStagedMediaIntoThePackage() throws {
        let scratch = try Scratch()
        let source = try scratch.file("Clip.mov")
        let store = PackageMediaStore()
        let path = try store.stage(copying: source)
        #expect(path == "Media/Clip.mov")
        // Before the first save, the staged copy is what's found.
        let project = Project(media: [item(at: path)])
        #expect(store.resolver.url(for: project.media[0]) == store.stagedURL(forPackagePath: path))

        let packageURL = scratch.directory.appending(path: "Project.montage")
        try write(ProjectPackage.fileWrapper(for: project, existing: nil, media: store), to: packageURL)
        let saved = packageURL.appending(path: path)
        #expect(FileManager.default.contentsEqual(atPath: saved.path, andPath: source.path))
        #expect(FileManager.default.fileExists(atPath: ProjectPackage.cacheDirectory(inPackageAt: packageURL).path))

        // Once saved, the package's copy is found, and the project reads back.
        store.packageURL = packageURL
        #expect(store.resolver.url(for: project.media[0])?.standardizedFileURL == saved.standardizedFileURL)
        #expect(try ProjectPackage.read(FileWrapper(url: packageURL)) == project)
    }

    @Test func keepsMediaWhenSavedAgain() throws {
        let scratch = try Scratch()
        let store = PackageMediaStore()
        let path = try store.stage(copying: scratch.file("Clip.mov"))
        var project = Project(media: [item(at: path)])
        let first = scratch.directory.appending(path: "First.montage")
        try write(ProjectPackage.fileWrapper(for: project, existing: nil, media: store), to: first)

        // Saved again elsewhere, as a move or a Save As does, from the package
        // as read, with nothing staged.
        project.settings.frameDuration = CMTime(value: 1, timescale: 25)
        let second = scratch.directory.appending(path: "Second.montage")
        let existing = try FileWrapper(url: first)
        try write(ProjectPackage.fileWrapper(for: project, existing: existing), to: second, original: first)
        #expect(FileManager.default.fileExists(atPath: second.appending(path: path).path))
        #expect(try ProjectPackage.read(FileWrapper(url: second)) == project)
    }

    @Test func leavesOutStagedMediaTheProjectNoLongerUses() throws {
        let scratch = try Scratch()
        let store = PackageMediaStore()
        _ = try store.stage(copying: scratch.file("Undone.mov"))
        let packageURL = scratch.directory.appending(path: "Project.montage")
        try write(ProjectPackage.fileWrapper(for: Project(), existing: nil, media: store), to: packageURL)
        #expect(!FileManager.default.fileExists(atPath: packageURL.appending(path: "Media/Undone.mov").path))
    }

    @Test func removesUnusedMediaOnlyWhenAsked() throws {
        let scratch = try Scratch()
        let store = PackageMediaStore()
        let path = try store.stage(copying: scratch.file("Clip.mov"))
        let packageURL = scratch.directory.appending(path: "Project.montage")
        try write(ProjectPackage.fileWrapper(for: Project(media: [item(at: path)]), existing: nil, media: store), to: packageURL)

        // The item is removed from the library: its file stays, for undo.
        let emptied = Project()
        let kept = try ProjectPackage.fileWrapper(for: emptied, existing: FileWrapper(url: packageURL))
        #expect(ProjectPackage.unusedMediaPaths(in: kept, for: emptied) == [path])

        let pruned = try ProjectPackage.fileWrapper(
            for: emptied, existing: FileWrapper(url: packageURL), removingUnusedMedia: true
        )
        let prunedURL = scratch.directory.appending(path: "Pruned.montage")
        try write(pruned, to: prunedURL, original: packageURL)
        #expect(!FileManager.default.fileExists(atPath: prunedURL.appending(path: path).path))
        #expect(ProjectPackage.unusedMediaPaths(in: pruned, for: emptied).isEmpty)
    }

    @Test func takesOutMediaLeftUnusedBeforeTheProjectWasOpened() throws {
        let scratch = try Scratch()
        let package = { (n: Int) in scratch.directory.appending(path: "Project \(n).montage") }
        let store = PackageMediaStore()
        let old = try store.stage(copying: scratch.file("Old.mov"))
        try write(ProjectPackage.fileWrapper(for: Project(media: [item(at: old)]), existing: nil, media: store), to: package(1))
        try write(ProjectPackage.fileWrapper(for: Project(), existing: FileWrapper(url: package(1))), to: package(2), original: package(1))
        #expect(FileManager.default.fileExists(atPath: package(2).appending(path: old).path))

        // Opened again: the removal can't be undone any more.
        let opened = try FileWrapper(url: package(2))
        let project = try ProjectPackage.read(opened)
        let media = PackageMediaStore(packageURL: package(2))
        media.discardableMediaPaths = Set(ProjectPackage.unusedMediaPaths(in: opened, for: project))
        #expect(media.discardableMediaPaths == [old])
        let new = try media.stage(copying: scratch.file("New.mov"))
        try write(ProjectPackage.fileWrapper(for: Project(media: [item(at: new)]), existing: opened, media: media), to: package(3), original: package(2))
        #expect(!FileManager.default.fileExists(atPath: package(3).appending(path: old).path))

        // Removed this session, it stays for undo.
        media.packageURL = package(3)
        try write(ProjectPackage.fileWrapper(for: Project(), existing: FileWrapper(url: package(3)), media: media), to: package(4), original: package(3))
        #expect(FileManager.default.fileExists(atPath: package(4).appending(path: new).path))
    }

    @Test func keepsTheCacheOnDiskThroughASave() throws {
        let scratch = try Scratch()
        let packageURL = scratch.directory.appending(path: "Project.montage")
        try write(ProjectPackage.fileWrapper(for: Project(), existing: nil), to: packageURL)
        // Read when the project was opened, before the cache had anything in it.
        let stale = try FileWrapper(url: packageURL)
        let thumbnail = ProjectPackage.cacheDirectory(inPackageAt: packageURL).appending(path: "thumb.jpg")
        try Data([1, 2, 3]).write(to: thumbnail)

        let store = PackageMediaStore(packageURL: packageURL)
        let wrapper = try ProjectPackage.fileWrapper(for: Project(), existing: stale, media: store)
        let savedURL = scratch.directory.appending(path: "Saved.montage")
        try write(wrapper, to: savedURL, original: packageURL)
        #expect(FileManager.default.fileExists(atPath: ProjectPackage.cacheDirectory(inPackageAt: savedURL).appending(path: "thumb.jpg").path))
    }

    @Test func opensAPackageWithoutMediaOrCache() throws {
        let scratch = try Scratch()
        let packageURL = scratch.directory.appending(path: "Project.montage")
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        try Data(#"{"formatVersion": 1}"#.utf8).write(to: packageURL.appending(path: "project.json"))
        #expect(try ProjectPackage.read(FileWrapper(url: packageURL)).media.isEmpty)
    }

    @Test func makesStagedNamesUnique() throws {
        let scratch = try Scratch()
        let store = PackageMediaStore()
        let source = try scratch.file("Clip.mov")
        let first = try store.stage(copying: source)
        let second = try store.stage(copying: source)
        let third = try store.stage(copying: source, takenPaths: ["Media/Clip 3.mov"])
        #expect([first, second, third] == ["Media/Clip.mov", "Media/Clip 2.mov", "Media/Clip 4.mov"])
        // The source is left where it was.
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func discardingAStagedFileFreesItsName() throws {
        let scratch = try Scratch()
        let store = PackageMediaStore()
        let source = try scratch.file("Clip.mov")
        let path = try store.stage(copying: source)
        let staged = try #require(store.stagedURL(forPackagePath: path))
        store.discardStaged(path)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(try store.stage(copying: source) == path)
    }

    @Test func uniqueNamesIgnoreCaseAndStayInTheMediaFolder() {
        #expect(ProjectPackage.uniqueMediaPath(for: "clip.MOV", avoiding: ["Media/Clip.mov"]) == "Media/clip 2.MOV")
        #expect(ProjectPackage.uniqueMediaPath(for: "a/../b", avoiding: []) == "Media/a-..-b")
        #expect(ProjectPackage.uniqueMediaPath(for: "Notes", avoiding: ["Media/Notes"]) == "Media/Notes 2")
    }

    @Test func aSaveFailsWhenThePackageHoldingItsMediaCannotBeRead() throws {
        var project = Project()
        project.media = [MediaItem(name: "A.mov", kind: .video, location: .package(path: "Media/A.mov"), metadata: MediaMetadata())]
        let missing = URL.temporaryDirectory.appending(path: "Missing \(UUID().uuidString).montage")

        #expect(throws: CocoaError.self) {
            try ProjectPackage.fileWrapper(for: project, existingAt: missing)
        }
        // With no media to lose, the project can still be saved somewhere.
        #expect(throws: Never.self) {
            try ProjectPackage.fileWrapper(for: Project(), existingAt: missing)
        }
    }

    @Test func aSaveLeavesAnUnreadablePackageInPlace() throws {
        let scratch = try Scratch()
        let store = PackageMediaStore()
        let path = try store.stage(copying: scratch.file("Clip.mov"))
        let project = Project(media: [item(at: path)])
        let packageURL = scratch.directory.appending(path: "Project.montage")
        try write(ProjectPackage.fileWrapper(for: project, existing: nil, media: store), to: packageURL)
        let saved = try Data(contentsOf: packageURL.appending(path: path))

        // The package can't be read, as when its permissions or its file
        // provider fail; staging no longer holds the media either.
        let fresh = PackageMediaStore(packageURL: packageURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: packageURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: packageURL.path) }
        #expect(throws: CocoaError.self) {
            try ProjectPackage.fileWrapper(for: project, existingAt: packageURL, media: fresh)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: packageURL.path)
        #expect(try Data(contentsOf: packageURL.appending(path: path)) == saved)
    }

    @Test(arguments: ["../Secret.mov", "Media/../../Secret.mov", "/etc/hosts", "Media/..", ""])
    func refusesMediaPathsThatLeaveThePackage(path: String) throws {
        let scratch = try Scratch()
        let packageURL = scratch.directory.appending(path: "Project.montage", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: packageURL.appending(path: "Media"), withIntermediateDirectories: true)
        _ = try scratch.file("Secret.mov")
        let store = PackageMediaStore(packageURL: packageURL)
        #expect(ProjectPackage.fileName(inMediaPath: path) == nil)
        #expect(store.url(forPackagePath: path) == nil)
        #expect(store.resolver.url(for: item(at: path)) == nil)
        #expect(store.expectedURL(for: item(at: path)) == nil)
    }
}
