import Foundation
import MontageEngine

/// Making the copies of media that play in their place (see `DerivedMedia`),
/// in the background, into the package's cache.
extension ProjectEditor {
    /// Finds the media's files, and the copies made of them, for preview.
    var playbackResolver: MediaResolver {
        mediaResolver.findingDerivedMedia(in: derivedMedia.store)
    }

    /// The kinds of copy preview plays: stereo copies of mono media always,
    /// and proxies when they're turned on.
    private var derivedMediaKinds: [DerivedMedia] {
        usesProxies ? [.stereoAudio, .proxy] : [.stereoAudio]
    }

    /// Makes any copy the project now needs that hasn't been made, such as a
    /// stereo copy of mono media once a clip of it is panned, or a proxy of
    /// a 4K video, and builds the preview again to play each once it's there.
    func makeDerivedMedia() {
        guard let store = derivedMedia.store else { return }
        let reversed = DerivedMedia.reversedCopies(neededIn: project)
        // A copy of a stretch of media no clip plays backwards now.
        for kind in derivedMediaTasks.keys {
            if case .reversed = kind, !reversed.values.contains(kind) { stopMakingDerivedMedia(kind) }
        }
        let needed = derivedMediaKinds.map { ($0, $0.media(neededIn: project)) }
            + Dictionary(grouping: reversed.keys) { reversed[$0]! }.map { kind, ids in (kind, project.media.filter { ids.contains($0.id) }) }
        for (kind, media) in needed {
            let missing = media.filter { item in
                let key = Self.settledKey(kind, item)
                guard !settledDerivedMedia.contains(key) else { return false }
                let source = mediaResolver.url(for: item)?.fileModificationDate
                guard store.existingURL(for: item, kind, madeSince: source) == nil else {
                    settledDerivedMedia.insert(key)
                    return false
                }
                return true
            }
            guard !missing.isEmpty else { continue }
            guard derivedMediaTasks[kind] == nil else {
                pendingDerivedMedia.insert(kind)
                continue
            }
            startMaking(kind, of: missing)
        }
    }

    private func startMaking(_ kind: DerivedMedia, of media: [MediaItem]) {
        let id = UUID()
        let resolver = mediaResolver, derivedMedia = derivedMedia
        let task = Task { [weak self] in
            for item in media {
                guard !Task.isCancelled else { return }
                guard let url = resolver.url(for: item) else { continue }
                let made = await derivedMedia.make(kind, for: item, from: url)
                guard !Task.isCancelled, let self else { return }
                // The other reversed copies went when this one was made.
                if case .reversed = kind { settledDerivedMedia = settledDerivedMedia.filter { !$0.hasPrefix("Reversed/\(item.id.uuidString)") } }
                // Made, or failed and not to be tried again from this file.
                settledDerivedMedia.insert(Self.settledKey(kind, item))
                // Each copy plays as soon as it's there.
                if made != nil { playbackController?.update(mediaResolver: playbackResolver) }
            }
            guard let self, derivedMediaTasks[kind]?.id == id else { return }
            derivedMediaTasks[kind] = nil
            if pendingDerivedMedia.remove(kind) != nil { makeDerivedMedia() }
        }
        derivedMediaTasks[kind] = (id, task)
    }

    private static func settledKey(_ kind: DerivedMedia, _ item: MediaItem) -> String {
        let sort = switch kind {
        case .stereoAudio: "Stereo"
        case .proxy: "Proxy"
        case .reversed: "Reversed"
        }
        return "\(sort)/\(kind.fileName(for: item))"
    }

    /// Forgets what's known of an item's copies, so they're looked for again.
    func forgetDerivedMedia(for mediaID: MediaItem.ID) {
        settledDerivedMedia = settledDerivedMedia.filter { !$0.contains(mediaID.uuidString) }
    }

    /// Throws away the copies of media taken out of the project, which
    /// would otherwise stay in its package. Undone, they're made again.
    func removeCopies(ofMediaRemovedFrom previous: Project) {
        guard let store = derivedMedia.store else { return }
        let removed = Set(previous.media.map(\.id)).subtracting(project.media.map(\.id))
        for id in removed {
            store.removeCopies(for: id)
            forgetDerivedMedia(for: id)
        }
    }

    /// Stops making copies, of one kind or every kind, such as when the
    /// project closes, rather than letting them run on. The next edit starts
    /// any that are still wanted again.
    func stopMakingDerivedMedia(_ kind: DerivedMedia? = nil) {
        for (key, running) in derivedMediaTasks where kind == nil || key == kind {
            running.task.cancel()
            derivedMediaTasks[key] = nil
            pendingDerivedMedia.remove(key)
        }
    }
}
