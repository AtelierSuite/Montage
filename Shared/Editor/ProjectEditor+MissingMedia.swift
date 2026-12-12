import Foundation
import MontageEngine
import MontageFormats

/// Finding the media whose files have gone, and pointing it at files again.
extension ProjectEditor {
    /// Looks for every media item's file, noting which can't be found, and
    /// puts in fresh bookmarks for any that turned out stale.
    ///
    /// The look is made off the main actor, as resolving bookmarks and
    /// reaching files on other volumes can take a while, and a project's
    /// worth of them longer. A look started while another's under way
    /// replaces it. Returns the look, for whoever needs `missingMediaIDs` to
    /// be up to date to wait for it.
    @discardableResult
    func checkMedia() -> Task<Void, Never> {
        mediaCheck?.cancel()
        let resolver = mediaResolver, media = project.media, store = cacheStore
        let check = Task { [weak self] in
            let (missing, changed) = await Self.missingMedia(in: media, resolver: resolver, cache: store)
            guard !Task.isCancelled, let self else { return }
            if missing != missingMediaIDs { missingMediaIDs = missing }
            if !changed.isEmpty { await mediaFilesChanged(changed) }

            let fresh = takeRefreshedBookmarks()
            if !fresh.isEmpty {
                amend { $0.replaceBookmarks(fresh) }
            }
        }
        mediaCheck = check
        return check
    }

    /// Follows files arriving for media that was opened without them, as
    /// a project's media comes down from iCloud after the project's opened:
    /// the preview is built again to play them, and what couldn't be made
    /// from them before is tried again.
    func mediaArrived(_ ids: Set<MediaItem.ID>) async {
        guard !ids.isEmpty else { return }
        for id in ids {
            await derivedMedia.forgetFailures(for: id)
            forgetDerivedMedia(for: id)
        }
        mediaArrivals += 1
        playbackController?.update(mediaResolver: playbackResolver)
        checkMedia()
        makeDerivedMedia()
    }

    /// Waits for the look under way, and any started meanwhile in its place,
    /// such as for the fresh bookmarks it found.
    func mediaChecked() async {
        while let check = mediaCheck {
            await check.value
            if mediaCheck == check { return }
        }
    }

    /// Throws away what was made from files replaced since, kept in memory
    /// or on disk, and makes it again.
    private func mediaFilesChanged(_ ids: Set<MediaItem.ID>) async {
        for id in ids {
            await thumbnails.removeThumbnails(for: id)
            await waveforms.removeWaveform(for: id)
            await derivedMedia.forgetFailures(for: id)
            forgetDerivedMedia(for: id)
        }
        mediaArrivals += 1
        playbackController?.update(mediaResolver: playbackResolver)
        makeDerivedMedia()
    }

    /// The media whose files can't be found, and of the rest, those whose
    /// cache was made from a file that has changed since.
    @concurrent
    private nonisolated static func missingMedia(
        in media: [MediaItem], resolver: MediaResolver, cache: (any MediaCacheStore)?
    ) async -> (missing: Set<MediaItem.ID>, changed: Set<MediaItem.ID>) {
        var missing = Set<MediaItem.ID>(), changed = Set<MediaItem.ID>()
        for item in media {
            guard let url = resolver.url(for: item), (try? url.checkResourceIsReachable()) == true else {
                missing.insert(item.id)
                continue
            }
            if let cache, let stamp = MediaFileStamp(fileAt: url), cache.checkSource(stamp, for: item.id) {
                changed.insert(item.id)
            }
        }
        return (missing, changed)
    }

    /// The media whose files can't be found, in library order.
    var missingMedia: [MediaItem] {
        project.media.filter { missingMediaIDs.contains($0.id) }
    }

    /// Points media at other files, as one undo step: the relink the user
    /// confirmed. Each item keeps its name, bin and clips, and takes the new
    /// file's location and what it's like. Whatever was made from the old
    /// files, if anything, is thrown away first, as it isn't of the new ones.
    /// Clips whose source points are in the file's timecode, as an edit
    /// decision list gives them, are moved onto it by the timecode it
    /// starts at.
    func relinkMedia(_ relinks: [MediaItem.ID: (location: MediaLocation, metadata: MediaMetadata)]) async {
        guard !relinks.isEmpty else { return }
        for id in relinks.keys {
            cacheStore?.removeCache(for: id)
            await thumbnails.removeThumbnails(for: id)
            await waveforms.removeWaveform(for: id)
            await derivedMedia.forgetFailures(for: id)
            forgetDerivedMedia(for: id)
        }
        perform(String(localized: "Action.RelinkMedia")) { project in
            for index in project.media.indices {
                guard let relink = relinks[project.media[index].id] else { continue }
                project.media[index].location = relink.location
                project.media[index].metadata = relink.metadata
                if let counting = project.media[index].sourceTimecode, let start = relink.metadata.timecode {
                    project.moveSourceRanges(of: project.media[index].id, ontoFileStartingAt: counting.offset(toStartOf: start))
                }
                project.media[index].sourceTimecode = nil
            }
        }
        // Done once the relinked media is no longer missing.
        await mediaChecked()
    }
}
