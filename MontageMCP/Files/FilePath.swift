import Foundation

/// Where the paths agents give lead.
enum FilePath {
    /// The full path given, with `~` as the user's own home folder: in the sandbox, `NSHomeDirectory()` is the app's container.
    static func expanded(_ path: String) throws -> String {
        let home = getpwuid(getuid())?.pointee.pw_dir.map { String(cString: $0) } ?? NSHomeDirectory()
        let path = path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path
        guard path.hasPrefix("/") else { throw ToolError("\"\(path)\" isn't a full path.") }
        return path
    }

    /// Where a path leads once every symlink and `..` is followed, for something there or for a file yet to be made in a folder that is.
    /// Nil otherwise, as for a symlink to nothing, which a file written there would follow.
    static func resolved(_ path: String) -> String? {
        // With a slash after it, a symlink would be followed rather than looked at.
        let path = trimmed(path)
        if let real = real(path) { return real }
        var info = stat()
        guard lstat(path, &info) != 0, errno == ENOENT else { return nil }
        let name = (path as NSString).lastPathComponent
        guard ![".", "..", "/", ""].contains(name), let folder = real((path as NSString).deletingLastPathComponent) else { return nil }
        return (folder as NSString).appendingPathComponent(name)
    }

    /// The path without slashes at its end.
    static func trimmed(_ path: String) -> String {
        let end = path.lastIndex { $0 != "/" }.map(path.index(after:))
        return end.map { String(path[..<$0]) } ?? (path.isEmpty ? "" : "/")
    }

    /// Whether a resolved path is for something in a package with this extension, rather than the package itself.
    static func isInsidePackage(_ path: String, extension fileExtension: String) -> Bool {
        URL(filePath: path).pathComponents.dropLast().contains { ($0 as NSString).pathExtension.lowercased() == fileExtension.lowercased() }
    }

    /// Whether a resolved path is a folder or something in it.
    static func isInside(_ path: String, folder: String) -> Bool {
        guard let folder = real(folder) else { return false }
        return URL(filePath: path).pathComponents.starts(with: URL(filePath: folder).pathComponents)
    }

    private static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

extension URL {
    /// Whether both are the same file on disk, whatever symlinks lead to it.
    func isSameFile(as other: URL) -> Bool {
        func identifier(_ url: URL) -> (any NSObjectProtocol)? {
            var url = url.resolvingSymlinksInPath()
            url.removeAllCachedResourceValues()
            return try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        }
        guard let one = identifier(self), let two = identifier(other) else { return false }
        return one.isEqual(two)
    }
}
