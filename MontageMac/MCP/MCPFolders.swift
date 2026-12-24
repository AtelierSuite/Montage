import Foundation
import Observation

/// The folders the user lets agents open, import, save and export in.
@MainActor
@Observable
final class MCPFolders {
    struct Folder: Codable, Identifiable {
        var path: String
        var bookmark: Data

        var id: String { path }
    }

    /// Access to a folder, let go of along with this.
    final class Access: Sendable {
        let url: URL

        init?(_ url: URL) {
            guard url.startAccessingSecurityScopedResource() else { return nil }
            self.url = url
        }

        deinit { url.stopAccessingSecurityScopedResource() }
    }

    /// A file agents may use, which can be reached for as long as `access` is kept.
    struct Location {
        var url: URL
        var access: Access
    }

    private static let defaultsKey = "MCPAuthorizedFolders"

    private(set) var folders: [Folder]

    init() {
        folders = Self.normalized(
            UserDefaults.standard.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([Folder].self, from: $0) } ?? []
        )
    }

    /// Each folder once: a path may come with a slash at its end or without.
    private static func normalized(_ folders: [Folder]) -> [Folder] {
        var paths: Set<String> = []
        return folders.map { Folder(path: FilePath.trimmed($0.path), bookmark: $0.bookmark) }.filter { paths.insert($0.path).inserted }
    }

    func add(_ url: URL) throws {
        let folder = Folder(path: FilePath.trimmed(url.path(percentEncoded: false)), bookmark: try url.bookmarkData(options: .withSecurityScope))
        folders = (folders.filter { $0.id != folder.id } + [folder])
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        save()
    }

    func remove(_ folder: Folder) {
        folders.removeAll { $0.id == folder.id }
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: Self.defaultsKey)
    }

    /// Access to each folder there now. One on a drive that isn't connected stays listed, and is looked for again each time.
    private func reachable() -> [Access] {
        defer {
            let normalized = Self.normalized(folders)
            if normalized.count != folders.count {
                folders = normalized
                save()
            }
        }
        return folders.indices.compactMap { index in
            let folder = folders[index]
            var isStale = false
            // Without mounting, as this is the main thread, and a server that's away would hold it up.
            guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                     bookmarkDataIsStale: &isStale), let access = Access(url) else { return nil }
            let path = FilePath.trimmed(url.path(percentEncoded: false))
            if isStale || path != folder.path {
                folders[index] = Folder(path: path, bookmark: (try? url.bookmarkData(options: .withSecurityScope)) ?? folder.bookmark)
                save()
            }
            return access
        }
    }

    /// The file at a path an agent gave, there or yet to be made, if it's in one of the folders.
    func locate(_ path: String) throws -> Location { try locate(path, in: reachable()) }

    func locate(_ paths: [String]) throws -> [Location] {
        let reachable = reachable()
        return try paths.map { try locate($0, in: reachable) }
    }

    private func locate(_ path: String, in reachable: [Access]) throws -> Location {
        let path = try FilePath.expanded(path)
        // Followed with every folder open, as a symlink in one may lead to another.
        guard let resolved = FilePath.resolved(path) else {
            let plain = URL(filePath: path).standardizedFileURL.path(percentEncoded: false)
            guard reachable.contains(where: { FilePath.isInside(plain, folder: $0.url.path(percentEncoded: false)) }) else {
                throw outside(path)
            }
            throw ToolError("There's nothing at \(path), or no folder to put it in.")
        }
        guard let access = reachable.first(where: { FilePath.isInside(resolved, folder: $0.url.path(percentEncoded: false)) }) else {
            throw outside(path)
        }
        return Location(url: URL(filePath: resolved), access: access)
    }

    private func outside(_ path: String) -> ToolError {
        let allowed = folders.map(\.path).joined(separator: ", ")
        return ToolError(
            "\(path) isn't in a folder the user has allowed. " + (allowed.isEmpty ? "None are allowed yet." : "Allowed: \(allowed).")
                + " The user can add folders in Montage > Settings > MCP."
        )
    }
}
