import Foundation

/// The folders the user lets assistants open, import, save and export in.
@MainActor
final class AssistantFolders {
    struct Folder {
        var url: URL
        var bookmark: Data

        var path: String { url.path(percentEncoded: false) }
    }

    private static let defaultsKey = "AssistantConnection.Folders"

    private(set) var folders: [Folder] = []

    /// Access is held until the app quits, since projects open from a folder are saved there long after.
    init() {
        for bookmark in UserDefaults.standard.array(forKey: Self.defaultsKey) as? [Data] ?? [] {
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale),
                  url.startAccessingSecurityScopedResource() else { continue }
            let fresh = isStale ? try? url.bookmarkData(options: .withSecurityScope) : nil
            folders.append(Folder(url: url, bookmark: fresh ?? bookmark))
        }
    }

    func add(_ urls: [URL]) throws {
        for url in urls where !folders.contains(where: { $0.url == url }) {
            folders.append(Folder(url: url, bookmark: try url.bookmarkData(options: .withSecurityScope)))
        }
        save()
    }

    func remove(_ path: String) {
        folders.removeAll { $0.path == path }
        save()
    }

    private func save() {
        UserDefaults.standard.set(folders.map(\.bookmark), forKey: Self.defaultsKey)
    }

    /// The file at a path an agent gave, if it's in one of the folders.
    func url(for path: String) throws -> URL {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        let path = path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path
        guard path.hasPrefix("/") else { throw ToolError("\"\(path)\" isn't a full path.") }
        let given = URL(filePath: path).standardizedFileURL
        // A file yet to be written can't be resolved itself, but its folder can.
        let url = FileManager.default.fileExists(atPath: given.path(percentEncoded: false))
            ? given.resolvingSymlinksInPath()
            : given.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: given.lastPathComponent)
        guard folders.contains(where: { url.pathComponents.starts(with: $0.url.resolvingSymlinksInPath().pathComponents) }) else {
            let allowed = folders.map(\.path).joined(separator: ", ")
            throw ToolError(
                "\(path) isn't in a folder the user has allowed. "
                    + (allowed.isEmpty ? "None are allowed yet." : "Allowed: \(allowed).")
                    + " The user can add folders in Montage with Tools > AI Assistants > Allowed Folders."
            )
        }
        return url
    }
}
