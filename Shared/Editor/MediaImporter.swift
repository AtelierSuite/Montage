import CoreMedia
import CoreTransferable
import Foundation
import MontageEngine
import MontageFormats
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Brings files into a project: reads what each one is, copies it into
/// staging to be saved into the package, and adds it to the library.
///
/// Imports run one batch after another, off the main actor. Each batch is
/// added to the library as one undo step when it's done; files that can't be
/// imported are collected in `failures` for the library to show.
@MainActor
@Observable
final class MediaImporter {
    /// How far the imports under way have got.
    struct Progress: Equatable {
        var completed: Int
        var total: Int
        /// The file being imported now.
        var currentName: String?
    }

    /// A file that couldn't be imported, and why.
    struct Failure: Identifiable, Equatable {
        let id = UUID()
        var name: String
        var message: String
    }

    /// Where a file to import comes from.
    enum Source: Sendable {
        /// A file the user chose, which may need security-scoped access.
        case file(URL)
        /// An item from the photo library, copied out as a file.
        case photo(PhotosPickerItem)
        /// A file the user chose, left where it is and found again through a
        /// bookmark.
        case reference(URL)
        /// A file dropped from another app, on its way.
        case dropped(name: String?, AsyncThrowingStream<Received, Error>)
    }

    /// What came of a drop: the file itself, or a copy of it.
    enum Received: Sendable {
        case original(name: String, bookmark: Data)
        case copy(ReceivedMedia)
    }

    /// The preference to leave imported files where they are, found again
    /// through bookmarks, rather than copying them into the project.
    nonisolated static let referencesFilesInPlaceKey = "Import.ReferencesFilesInPlace"

    nonisolated static var referencesFilesInPlace: Bool {
        UserDefaults.standard.bool(forKey: referencesFilesInPlaceKey)
    }

    /// The kinds of file offered for import.
    static let importableTypes: [UTType] = [.movie, .audio, .image]

    /// Nil when nothing is being imported.
    private(set) var progress: Progress?
    /// Files that couldn't be imported, until they've been shown.
    var failures: [Failure] = []

    /// Where imported files are staged. Replaced if the document is.
    @ObservationIgnored var store: PackageMediaStore
    @ObservationIgnored private weak var editor: ProjectEditor?
    @ObservationIgnored private var queue: Task<Void, Never>?

    init(store: PackageMediaStore, editor: ProjectEditor) {
        self.store = store
        self.editor = editor
        editor.importForPaste = { [weak self] in await self?.importForPaste($0) ?? [:] }
    }

    /// Brings in the files of media pasted from another project, copied into
    /// this one, without adding them to the library: the paste does. Files
    /// that can't be read are listed in `failures` and left out.
    func importForPaste(_ files: [URL]) async -> [URL: MediaItem] {
        var items: [URL: MediaItem] = [:]
        for url in files {
            let taken = (editor?.project.packageMediaPaths ?? []).union(items.values.compactMap {
                if case .package(let path) = $0.location { path } else { nil }
            })
            do {
                items[url] = try await Self.prepare(.file(url), store: store, takenPaths: taken)
            } catch {
                failures.append(Failure(name: url.lastPathComponent, message: Self.message(for: error)))
            }
        }
        return items
    }

    /// Stages files for whoever's waiting for them, without adding them to
    /// the library, and returns rather than lists those that can't be read.
    /// Cancelled, it throws, and keeps none of them.
    func prepareFiles(_ files: [URL]) async throws -> (items: [MediaItem], failures: [Failure]) {
        var items: [MediaItem] = []
        var failures: [Failure] = []
        for url in files where !Task.isCancelled {
            let taken = (editor?.project.packageMediaPaths ?? []).union(items.compactMap {
                if case .package(let path) = $0.location { path } else { nil }
            })
            do {
                let source = Self.referencesFilesInPlace ? Source.reference(url) : .file(url)
                items.append(try await Self.prepare(source, store: store, takenPaths: taken))
            } catch {
                failures.append(Failure(name: url.lastPathComponent, message: Self.message(for: error)))
            }
        }
        if Task.isCancelled {
            discard(items)
            throw CancellationError()
        }
        return (items, failures)
    }

    /// Throws away the staged files of items that won't be added after all.
    func discard(_ items: [MediaItem]) {
        for case .package(let path) in items.map(\.location) { store.discardStaged(path) }
    }

    /// Imports files the user chose: copied into the project, or left where
    /// they are if that's what's preferred. Stills among them are put on the
    /// timeline at `placingAt`, if it's given.
    func importFiles(_ urls: [URL], placingAt time: CMTime? = nil) {
        enqueue(urls.map(Self.referencesFilesInPlace ? Source.reference : Source.file), placingAt: time)
    }

    /// Imports what was dropped from another app. Returns whether there was
    /// anything to import. The files are asked for now, while the drop still
    /// gives access to them.
    func importDropped(_ providers: [NSItemProvider]) -> Bool {
        let sources = providers.compactMap { provider in
            Self.mediaType(of: provider).map { type in
                Source.dropped(name: provider.suggestedName,
                               Self.receive(provider, as: type, inPlace: Self.referencesFilesInPlace))
            }
        }
        enqueue(sources)
        return !sources.isEmpty
    }

    private nonisolated static func mediaType(of provider: NSItemProvider) -> UTType? {
        provider.registeredContentTypes.first { type in [UTType.movie, .audio, .image].contains { type.conforms(to: $0) } }
    }

    func importPhotos(_ items: [PhotosPickerItem], placingAt time: CMTime? = nil) {
        enqueue(items.map(Source.photo), placingAt: time)
    }

    func enqueue(_ sources: [Source], placingAt time: CMTime? = nil) {
        guard !sources.isEmpty else { return }
        var progress = self.progress ?? Progress(completed: 0, total: 0)
        progress.total += sources.count
        self.progress = progress

        let previous = queue
        queue = Task {
            await previous?.value
            await run(sources, placingAt: time)
        }
    }

    private func run(_ sources: [Source], placingAt time: CMTime?) async {
        var items: [MediaItem] = []
        for source in sources {
            progress?.currentName = source.displayName
            let store = self.store
            let taken = editor?.project.packageMediaPaths ?? []
            do {
                items.append(try await Self.prepare(source, store: store, takenPaths: taken))
            } catch {
                failures.append(Failure(name: source.displayName ?? "", message: Self.message(for: error)))
            }
            progress?.completed += 1
        }
        if let time {
            editor?.addMedia(items, placingStillsAt: time)
        } else {
            editor?.addMedia(items)
        }
        if let progress, progress.completed >= progress.total {
            self.progress = nil
        }
    }

    /// Reads a file and stages it, off the main actor: both take a while for
    /// a long video.
    @concurrent
    private nonisolated static func prepare(
        _ source: Source, store: PackageMediaStore, takenPaths: Set<String>
    ) async throws -> MediaItem {
        switch source {
        case .file(let url):
            let path = try stageCoordinated(url, store: store, takenPaths: takenPaths)
            // The staged copy is read, as the original may be in cloud storage.
            guard let staged = store.stagedURL(forPackagePath: path) else { throw CocoaError(.fileNoSuchFile) }
            do {
                return item(named: url.lastPathComponent, try await MediaProbe.probe(staged), at: path)
            } catch {
                store.discardStaged(path)
                throw error
            }

        case .reference(let url):
            let isAccessing = url.startAccessingSecurityScopedResource()
            defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
            guard let bookmark = try Self.reference(to: url) else {
                return try await prepare(.file(url), store: store, takenPaths: takenPaths)
            }
            return try await Self.item(named: url.lastPathComponent, bookmarkedAs: bookmark)

        case .dropped(_, let received):
            switch try await received.first(where: { _ in true }) {
            case nil: throw CocoaError(.fileReadNoSuchFile)
            case .original(let name, let bookmark):
                return try await Self.item(named: name, bookmarkedAs: bookmark)
            case .copy(let file):
                return try await Self.item(moving: file, store: store, takenPaths: takenPaths)
            }

        case .photo(let item):
            guard let file = try await item.loadTransferable(type: ReceivedMedia.self) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return try await Self.item(moving: file, store: store, takenPaths: takenPaths)
        }
    }

    /// A received copy as media: it's the app's own, so it's moved into
    /// staging, not copied.
    private nonisolated static func item(
        moving file: ReceivedMedia, store: PackageMediaStore, takenPaths: Set<String>
    ) async throws -> MediaItem {
        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        let probed = try await MediaProbe.probe(file.url)
        let name = file.url.lastPathComponent
        let path = try store.stage(moving: file.url, takenPaths: takenPaths)
        return item(named: name, probed, at: path)
    }

    // MARK: - Leaving files in place

    private nonisolated static func item(named name: String, bookmarkedAs bookmark: Data) async throws -> MediaItem {
        // Keeps the access the bookmark brings until it's been read.
        let bookmarks = MediaBookmarks()
        defer { bookmarks.forget(bookmark) }
        guard let url = bookmarks.url(for: bookmark) else { throw CocoaError(.fileNoSuchFile) }
        let probed = try await MediaProbe.probe(url)
        return MediaItem(name: name, kind: probed.kind, location: .bookmark(bookmark), metadata: probed.metadata)
    }

    /// A bookmark to a file the app has access to. On iOS, where not every
    /// app files come from allows one, nil if it doesn't lead back to the
    /// file, for it to be copied instead.
    nonisolated static func reference(to url: URL) throws -> Data? {
        #if os(macOS)
        return try MediaBookmarks.bookmark(for: url)
        #else
        var bookmark: Data?
        var coordinationError: NSError?
        // Coordinated, so a file in cloud storage is downloaded first.
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            bookmark = try? MediaBookmarks.bookmark(for: readURL)
        }
        if let coordinationError { throw coordinationError }
        guard let bookmark, MediaBookmarks().url(for: bookmark) != nil else { return nil }
        return bookmark
        #endif
    }

    /// The file is only there until the provider's handler returns, so it's
    /// bookmarked or copied in it.
    private nonisolated static func receive(
        _ provider: NSItemProvider, as type: UTType, inPlace: Bool
    ) -> AsyncThrowingStream<Received, Error> {
        let (stream, continuation) = AsyncThrowingStream<Received, Error>.makeStream()
        _ = provider.loadFileRepresentation(for: type, openInPlace: inPlace) { url, isOriginal, error in
            do {
                guard let url else { throw error ?? CocoaError(.fileReadNoSuchFile) }
                let isAccessing = url.startAccessingSecurityScopedResource()
                defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
                if isOriginal, let bookmark = try reference(to: url) {
                    continuation.yield(.original(name: url.lastPathComponent, bookmark: bookmark))
                } else {
                    continuation.yield(.copy(try ReceivedMedia(copying: url)))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        return stream
    }

    /// Copies a chosen file into staging. The read is coordinated, so a file
    /// in cloud storage that isn't on the device yet is downloaded first.
    nonisolated static func stageCoordinated(
        _ url: URL, store: PackageMediaStore, takenPaths: Set<String>
    ) throws -> String {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<String, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            result = Result { try store.stage(copying: readURL, takenPaths: takenPaths) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private nonisolated static func item(named name: String, _ probed: ProbedMedia, at path: String) -> MediaItem {
        MediaItem(name: name, kind: probed.kind, location: .package(path: path), metadata: probed.metadata)
    }

    static func message(for error: Error) -> String {
        let error = error as NSError
        return [error.localizedDescription, error.localizedRecoverySuggestion]
            .compactMap { $0 }.joined(separator: " ")
    }
}

extension MediaImporter.Source {
    var displayName: String? {
        switch self {
        case .file(let url), .reference(let url): url.lastPathComponent
        case .dropped(let name, _): name
        case .photo: nil
        }
    }
}

/// A movie or image from the photo library, received as a file rather than
/// in memory, and copied somewhere the app can keep it before the system
/// takes the original away.
struct ReceivedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try ReceivedMedia(copying: $0.file) }
        FileRepresentation(importedContentType: .image) { try ReceivedMedia(copying: $0.file) }
    }

    /// Copies into a folder of its own, so the file keeps its name.
    init(copying file: URL) throws {
        let folder = URL.temporaryDirectory
            .appending(path: "Montage Received/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: file.lastPathComponent, directoryHint: .notDirectory)
        try FileManager.default.copyItem(at: file, to: url)
    }
}
