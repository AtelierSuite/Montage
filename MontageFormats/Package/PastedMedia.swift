import Foundation
import MontageEngine

extension MediaResolver {
    /// Whether an item copied from another project has its file here
    /// already, rather than a different one that took the same path in this
    /// project's package. `source` is the file it had there; when that's
    /// gone, there's nothing to tell them apart by.
    public func hasFile(for item: MediaItem, copiedFrom source: URL?) -> Bool {
        guard let file = url(for: item) else { return false }
        guard case .package = item.location, let source, source != file else { return true }
        guard let original = Self.fingerprint(of: source) else { return true }
        return original == Self.fingerprint(of: file)
    }

    /// A file's length and its first and last bytes, quick to read however
    /// long the video.
    private static func fingerprint(of url: URL) -> [Data]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let count = 65_536
        guard let length = try? handle.seekToEnd() else { return nil }
        do {
            try handle.seek(toOffset: 0)
            let start = try handle.read(upToCount: count) ?? Data()
            try handle.seek(toOffset: length - min(length, UInt64(count)))
            let end = try handle.read(upToCount: count) ?? Data()
            return [Data("\(length)".utf8), start, end]
        } catch {
            return nil
        }
    }
}
