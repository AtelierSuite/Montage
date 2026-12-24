import CoreGraphics
import Foundation
import ImageIO
import MontageEngine
import Synchronization
import UniformTypeIdentifiers

/// Thumbnails and waveforms kept in the project package's `Cache/` folder,
/// so they're made once rather than every time the project's opened:
///
///     Cache/
///     ├── Thumbnails/<media ID>/220x124.jpg          the library's pictures
///     ├── Thumbnails/<media ID>/h60/2000.jpg         timeline frames, by height, then milliseconds
///     ├── Waveforms/<media ID>.peaks                 `WaveformPeaks.encoded()`
///     ├── Sources/<media ID>.json                    the `MediaFileStamp` it was all made from
///     ├── Stereo/<media ID>-<source>.m4a             mono media's sound on both channels
///     └── Proxies/<media ID>-<source>.mov            large video, smaller, for preview
///
/// Files are written straight into the package on disk as they're made,
/// between saves, and `ProjectPackage` keeps the folder whenever it writes
/// the package. Nothing in it is needed: the folder may be deleted at any
/// time, and whatever's missing is made again from the media when it's next
/// asked for. Until the project is first saved there's nowhere to keep
/// anything, and the caches in memory are all there is.
public final class PackageCache: MediaCacheStore, DerivedMediaStore, Sendable {
    static let thumbnailsDirectoryName = "Thumbnails"
    static let waveformsDirectoryName = "Waveforms"
    static let sourcesDirectoryName = "Sources"

    private let location: Mutex<URL?>

    public init(packageURL: URL? = nil) {
        location = Mutex(packageURL)
    }

    /// Where the project's package is on disk, once it has been saved. Set
    /// whenever it changes, as `PackageMediaStore.packageURL` is.
    public var packageURL: URL? {
        get { location.withLock { $0 } }
        set { location.withLock { $0 = newValue } }
    }

    private var cacheDirectory: URL? {
        packageURL.map(ProjectPackage.cacheDirectory(inPackageAt:))
    }

    // MARK: - Thumbnails

    public func thumbnail(for key: ThumbnailCache.Key, madeSince date: Date?) async -> CGImage? {
        guard let base = thumbnailURL(for: key) else { return nil }
        for pathExtension in ["jpg", "png"] {
            let url = base.appendingPathExtension(pathExtension)
            guard !url.isOlder(than: date), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            return image
        }
        return nil
    }

    public func store(_ image: CGImage, for key: ThumbnailCache.Key) async {
        guard let base = thumbnailURL(for: key) else { return }
        // JPEG, unless the picture has see-through parts to keep.
        let type: UTType = switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: .jpeg
        default: .png
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return }
        write(data as Data, to: base.appendingPathExtension(type == .jpeg ? "jpg" : "png"))
    }

    /// The file for a key, without its extension.
    private func thumbnailURL(for key: ThumbnailCache.Key) -> URL? {
        guard let folder = thumbnailsDirectory(for: key.mediaID) else { return nil }
        if let milliseconds = key.milliseconds {
            return folder.appending(path: "h\(key.height)", directoryHint: .isDirectory)
                .appending(path: String(milliseconds), directoryHint: .notDirectory)
        }
        return folder.appending(path: "\(key.width)x\(key.height)", directoryHint: .notDirectory)
    }

    private func thumbnailsDirectory(for mediaID: MediaItem.ID) -> URL? {
        cacheDirectory?.appending(path: Self.thumbnailsDirectoryName, directoryHint: .isDirectory)
            .appending(path: mediaID.uuidString, directoryHint: .isDirectory)
    }

    // MARK: - Waveforms

    public func waveform(for mediaID: MediaItem.ID, madeSince date: Date?) async -> WaveformPeaks? {
        guard let url = waveformURL(for: mediaID), !url.isOlder(than: date), let data = try? Data(contentsOf: url) else { return nil }
        return WaveformPeaks(encoded: data)
    }

    public func store(_ waveform: WaveformPeaks, for mediaID: MediaItem.ID) async {
        guard let url = waveformURL(for: mediaID) else { return }
        write(waveform.encoded(), to: url)
    }

    private func waveformURL(for mediaID: MediaItem.ID) -> URL? {
        cacheDirectory?.appending(path: Self.waveformsDirectoryName, directoryHint: .isDirectory)
            .appending(path: "\(mediaID.uuidString).peaks", directoryHint: .notDirectory)
    }

    // MARK: - Copies of media

    public func url(for item: MediaItem, _ kind: DerivedMedia) -> URL? {
        copiesDirectory(kind)?.appending(path: kind.fileName(for: item), directoryHint: .notDirectory)
    }

    /// Makes the copy's folder in the package's `Cache/`, if the package and
    /// its cache are still there; never the package itself.
    public func prepareFolder(for url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        let cache = folder.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cache.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        if FileManager.default.fileExists(atPath: folder.path) { return true }
        return (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)) != nil
    }

    private func copiesDirectory(_ kind: DerivedMedia) -> URL? {
        let name = switch kind {
        case .stereoAudio: "Stereo"
        case .proxy: "Proxies"
        case .reversed: "Reversed"
        }
        return cacheDirectory?.appending(path: name, directoryHint: .isDirectory)
    }

    /// Throws away every copy made from a media item, whatever file it was
    /// made from.
    public func removeCopies(for mediaID: MediaItem.ID) {
        let prefix = mediaID.uuidString + "-"
        for kind in DerivedMedia.sorts {
            guard let folder = copiesDirectory(kind),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names where name.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: folder.appending(path: name, directoryHint: .notDirectory))
            }
        }
    }

    public func removeOtherCopies(of item: MediaItem, than kind: DerivedMedia) {
        guard let folder = copiesDirectory(kind),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let kept = kind.fileName(for: item)
        for name in names where name.hasPrefix(item.id.uuidString + "-") && name != kept {
            try? FileManager.default.removeItem(at: folder.appending(path: name, directoryHint: .notDirectory))
        }
    }

    // MARK: - Sources

    private func sourceURL(for mediaID: MediaItem.ID) -> URL? {
        cacheDirectory?.appending(path: Self.sourcesDirectoryName, directoryHint: .isDirectory)
            .appending(path: "\(mediaID.uuidString).json", directoryHint: .notDirectory)
    }

    public func checkSource(_ stamp: MediaFileStamp, for mediaID: MediaItem.ID) -> Bool {
        guard let url = sourceURL(for: mediaID) else { return false }
        let recorded = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(MediaFileStamp.self, from: $0) }
        guard recorded != stamp else { return false }
        // Nothing recorded, as in a cache made before stamps were: taken
        // as made from the file as it is.
        let stale = recorded != nil
        if stale { removeCache(for: mediaID) }
        if let data = try? JSONEncoder().encode(stamp) { write(data, to: url) }
        return stale
    }

    // MARK: - Clearing

    /// Throws away everything made from a media item, such as when it's
    /// relinked to another file and what was made from the old one is wrong.
    public func removeCache(for mediaID: MediaItem.ID) {
        if let folder = thumbnailsDirectory(for: mediaID) { try? FileManager.default.removeItem(at: folder) }
        if let url = waveformURL(for: mediaID) { try? FileManager.default.removeItem(at: url) }
        if let url = sourceURL(for: mediaID) { try? FileManager.default.removeItem(at: url) }
        removeCopies(for: mediaID)
    }

    /// Writes a file of the cache, making its folder if need be. A write
    /// that fails is let go: the file is made again next time.
    private func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
