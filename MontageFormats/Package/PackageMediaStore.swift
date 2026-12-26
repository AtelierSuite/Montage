import Foundation
import MontageEngine
import Synchronization

/// The media of one open project: what's already in its package, and what
/// has been imported since it was last saved.
///
/// Importing copies a file into a staging folder outside the package, and the
/// new media item points at the path it will have inside the package, such as
/// `Media/Clip.mov`. Saving adds the staged files to the package (see
/// `ProjectPackage.fileWrapper(for:existing:media:)`), by reference rather
/// than by reading them into memory. Until then, and whenever the package's
/// copy can't be found, `resolver` finds the staged copy instead.
///
/// The document owns one of these for as long as it's open, and tells it
/// where the package is whenever that changes: when it's first saved, renamed
/// or moved. The staging folder is deleted when the store goes away.
public final class PackageMediaStore: Sendable {
    private struct State {
        var packageURL: URL?
        /// Staged files, by their path in the package.
        var staged: [String: URL] = [:]
        /// Files in the package that no media item pointed at when it was
        /// opened, so no undo can bring them back.
        var discardable: Set<String> = []
    }

    private let state: Mutex<State>
    /// Where imported files wait to be saved into the package.
    public let stagingDirectory: URL
    /// Media left where it was, on the Mac, rather than copied in.
    public let bookmarks = MediaBookmarks()

    public init(packageURL: URL? = nil) {
        state = Mutex(State(packageURL: packageURL))
        stagingDirectory = Self.stagingRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    /// Holds the staging folders of every store made since the app launched.
    static let stagingRoot = URL.temporaryDirectory
        .appending(path: "Montage Media \(UUID().uuidString)", directoryHint: .isDirectory)

    /// Deletes every store's staged files as the app quits, when the stores themselves don't go away.
    public static func discardAllStaged() {
        try? FileManager.default.removeItem(at: stagingRoot)
    }

    deinit {
        try? FileManager.default.removeItem(at: stagingDirectory)
    }

    /// Files in the package left behind by media removed before the project
    /// was opened, for the next save to take out of the package.
    public var discardableMediaPaths: Set<String> {
        get { state.withLock { $0.discardable } }
        set { state.withLock { $0.discardable = newValue } }
    }

    /// Where the project's package is on disk, once it has been saved.
    public var packageURL: URL? {
        get { state.withLock { $0.packageURL } }
        set { state.withLock { $0.packageURL = newValue } }
    }

    /// Finds the files behind the project's media: in the package if they're
    /// there, or where they were staged if they haven't been saved yet, and
    /// through its bookmark for media left where it was.
    public var resolver: MediaResolver {
        MediaResolver { [self] item in
            switch item.location {
            case .package(let path): url(forPackagePath: path)
            case .bookmark(let data): bookmarks.url(for: data)
            }
        }
    }

    public func url(forPackagePath path: String) -> URL? {
        guard ProjectPackage.isInsidePackage(path) else { return nil }
        let (packageURL, staged) = state.withLock { ($0.packageURL, $0.staged[path]) }
        if let packageURL {
            let url = packageURL.appending(path: path, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return staged
    }

    /// Where the file behind an item is to be, whether or not it's there:
    /// in the package, as a file in iCloud may not be yet, or wherever it's
    /// staged or bookmarked.
    public func expectedURL(for item: MediaItem) -> URL? {
        switch item.location {
        case .package(let path):
            guard ProjectPackage.isInsidePackage(path) else { return nil }
            let (packageURL, staged) = state.withLock { ($0.packageURL, $0.staged[path]) }
            return staged ?? packageURL?.appending(path: path, directoryHint: .notDirectory)
        case .bookmark(let data):
            return bookmarks.url(for: data)
        }
    }

    public func stagedURL(forPackagePath path: String) -> URL? {
        state.withLock { $0.staged[path] }
    }

    // MARK: - Staging

    /// Copies a file into staging, ready to be saved into the package, and
    /// returns the path it will have there. The copy is a clone where the
    /// file system can make one, so it costs no space until either changes.
    ///
    /// The file keeps its name, made unique against `takenPaths` (the paths of
    /// the project's media), whatever else is staged and whatever is in the
    /// package already.
    public func stage(copying url: URL, takenPaths: Set<String> = []) throws -> String {
        try stage(named: url.lastPathComponent, takenPaths: takenPaths) { try FileManager.default.copyItem(at: url, to: $0) }
    }

    /// Copies a file chosen outside the app into staging. The read is
    /// coordinated, so one in cloud storage that isn't on the device yet is
    /// downloaded first.
    public func stage(copyingCoordinated url: URL, takenPaths: Set<String> = []) throws -> String {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        return try ProjectInterchange.coordinatedRead(url) { try stage(copying: $0, takenPaths: takenPaths) }
    }

    /// Moves a file into staging: one this app made for the purpose, such as
    /// a copy received from the photo library.
    public func stage(moving url: URL, takenPaths: Set<String> = []) throws -> String {
        try stage(named: url.lastPathComponent, takenPaths: takenPaths) { try FileManager.default.moveItem(at: url, to: $0) }
    }


    /// Throws a staged file away, as when it turns out it can't be used.
    public func discardStaged(_ path: String) {
        guard let url = state.withLock({ $0.staged.removeValue(forKey: path) }) else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    /// Stages a file called `name` that `transfer` puts at the URL it's
    /// given: copied, moved, or unpacked from an archive straight there.
    func stage(named name: String, takenPaths: Set<String> = [], transfer: (URL) throws -> Void) throws -> String {
        let fileManager = FileManager.default
        // Each file gets a folder of its own, so it can keep its name in
        // staging whatever name it has in the package.
        let folder = stagingDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appending(path: name, directoryHint: .notDirectory)
        do {
            try transfer(destination)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }

        return state.withLock { state in
            var taken = takenPaths.union(state.staged.keys)
            if let packageURL = state.packageURL {
                let media = packageURL.appending(path: ProjectPackage.mediaDirectoryName, directoryHint: .isDirectory)
                let names = (try? fileManager.contentsOfDirectory(atPath: media.path)) ?? []
                taken.formUnion(names.map { ProjectPackage.mediaPath(forFileName: $0) })
            }
            let path = ProjectPackage.uniqueMediaPath(for: name, avoiding: taken)
            state.staged[path] = destination
            return path
        }
    }
}
