import AppKit
import MontageEngine
import MontageFormats
import Synchronization

/// A project open on the Mac: the project package it was read from.
@MainActor
final class ProjectDocument: NSDocument {
    /// Tells the project apart from the others open, for as long as it is.
    let id = UUID()
    /// The project as its window edits it. Its undo steps go to the
    /// document's undo manager, which is how the document knows it changed.
    let editor: ProjectEditor
    /// The media imported into the project but not saved yet, and where the
    /// package is, so the editor finds media before and after it's saved.
    let media = PackageMediaStore()
    /// Thumbnails and waveforms, kept in the package's cache folder.
    let cache: PackageCache
    /// Brings files into the project, staged in `media` until it's saved.
    private(set) lazy var importer = MediaImporter(store: media, editor: editor)
    /// Reaches the folder an agent opened or saved the project in, for later saves.
    var folderAccess: MCPFolders.Access? {
        didSet {
            if let folderAccess { ExportHolds.shared.add(folderAccess, forDocument: id) }
        }
    }

    override init() {
        let cache = PackageCache()
        self.cache = cache
        editor = ProjectEditor(project: Project(), cache: cache)
        super.init()
        hasUndoManager = true
        editor.undoManager = undoManager
        editor.takeRefreshedBookmarks = { [media] in media.bookmarks.takeRefreshedBookmarks() }
        // Changes that aren't undo steps still need saving.
        editor.onAmend = { [weak self] in self?.updateChangeCount(.changeDone) }
        editor.mediaResolver = media.resolver
    }

    // Set when the document is opened, first saved, renamed or moved.
    override var fileURL: URL? {
        didSet {
            media.packageURL = fileURL
            cache.packageURL = fileURL
        }
    }

    /// The project's name: what exports are named after, and what an import
    /// report is titled without a better one. Taken from the file's name
    /// rather than the document's display name, which has the extension
    /// when Finder shows every extension.
    var name: String { fileURL?.deletingPathExtension().lastPathComponent ?? displayName }

    override class var autosavesInPlace: Bool { true }

    override func makeWindowControllers() {
        addWindowController(ProjectWindowController(editor: editor, importer: importer))
    }

    // A change still held marks the document edited before it's asked
    // whether it can close.
    override func canClose(
        withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        editor.endPendingChanges()
        super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
    }

    override func close() {
        editor.close()
        super.close()
        folderAccess = nil
    }

    // MARK: - Reading and writing

    // Documents are read on the main thread: `canConcurrentlyReadDocuments`
    // isn't on. They're written on another thread, from a snapshot taken on
    // the main thread as the save begins, so saving a project, and the
    // first save of a project with long videos imported into it, which
    // copies them into the package, doesn't hold up editing.

    /// What a save writes: the project as it was when the save began, and
    /// the package on disk that its media and caches are kept from.
    private struct SaveSnapshot: Sendable {
        var project: Project
        var existingURL: URL?
        var isMidGesture = false
    }

    /// The snapshot of the latest save, for the thread that writes it.
    private nonisolated let saveSnapshot = Mutex<SaveSnapshot?>(nil)

    override func save(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping (Error?) -> Void
    ) {
        // The document may close, and let go of its folder, before it's written.
        let access = folderAccess
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            // What was saved of a drag may be taken back without a step to undo.
            if error == nil, let self, saveSnapshot.withLock({ $0?.isMidGesture }) == true { updateChangeCount(.changeDone) }
            withExtendedLifetime(access) { completionHandler(error) }
        }
    }

    // Asked for as a save takes in the changes made so far, so none made meanwhile counts as saved without being written.
    override func changeCountToken(for saveOperation: NSDocument.SaveOperationType) -> Any {
        // Carried on as a step that's saved, a change wouldn't mark the document.
        editor.endCoalescing()
        // An untitled project has only been autosaved, but its media is
        // there too.
        let snapshot = SaveSnapshot(
            project: editor.project, existingURL: fileURL ?? autosavedContentsFileURL,
            isMidGesture: editor.gestureBaseline.map { $0 != editor.project } ?? false
        )
        saveSnapshot.withLock { $0 = snapshot }
        return super.changeCountToken(for: saveOperation)
    }

    override func canAsynchronouslyWrite(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType
    ) -> Bool {
        true
    }

    override nonisolated func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        let project = try ProjectPackage.read(fileWrapper)
        // Media removed in an earlier session is out of undo's reach now, so
        // its files are taken out of the package by the next save.
        let unused = Set(ProjectPackage.unusedMediaPaths(in: fileWrapper, for: project))
        media.discardableMediaPaths = unused
        MainActor.assumeIsolated {
            editor.replace(with: project)
            if !unused.isEmpty {
                // After reading, which leaves the document unchanged.
                DispatchQueue.main.async { [weak self] in self?.updateChangeCount(.changeDone) }
            }
        }
    }

    override nonisolated func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        let snapshot: SaveSnapshot
        if Thread.isMainThread {
            // Written on the main thread, as when duplicating, the project
            // is read as it is now.
            snapshot = MainActor.assumeIsolated {
                SaveSnapshot(project: editor.project, existingURL: fileURL ?? autosavedContentsFileURL)
            }
        } else {
            // On the writing thread, while the main thread waits for the
            // snapshot to be taken; the save took it as it began.
            guard let saved = saveSnapshot.withLock({ $0 }) else { throw CocoaError(.fileWriteUnknown) }
            snapshot = saved
        }
        // Only the project is written again: media and caches already in
        // the package on disk are left where they are.
        // NSDocument lets the main thread go on once this returns, and writes
        // the wrapper here, copying in staged media as it goes.
        return try ProjectPackage.fileWrapper(for: snapshot.project, existingAt: snapshot.existingURL, media: media)
    }
}
