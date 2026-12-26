import CoreMedia
import Foundation
import MontageEngine
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension UTType {
    /// Clips copied off a project's timeline.
    static let montageClips = UTType(exportedAs: "com.tsubuzaki.Montage.clips")
}

/// Clips on the system pasteboard, with where their media's files were, so
/// a paste into another project can bring the media along.
struct PastedClips: Codable {
    var clipboard: ClipClipboard
    var files: [MediaItem.ID: URL]
}

@MainActor
enum ClipPasteboard {
    static func write(_ clips: PastedClips) {
        guard let data = try? JSONEncoder().encode(clips) else { return }
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType(UTType.montageClips.identifier))
        #else
        UIPasteboard.general.setData(data, forPasteboardType: UTType.montageClips.identifier)
        #endif
    }

    static func read() -> PastedClips? {
        #if os(macOS)
        let data = NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(UTType.montageClips.identifier))
        #else
        let data = UIPasteboard.general.data(forPasteboardType: UTType.montageClips.identifier)
        #endif
        return data.flatMap { try? JSONDecoder().decode(PastedClips.self, from: $0) }
    }

    /// Whether there are clips to paste, without reading them.
    static var hasClips: Bool {
        #if os(macOS)
        NSPasteboard.general.availableType(from: [NSPasteboard.PasteboardType(UTType.montageClips.identifier)]) != nil
        #else
        UIPasteboard.general.contains(pasteboardTypes: [UTType.montageClips.identifier])
        #endif
    }
}

/// Copying, cutting, pasting and duplicating clips.
extension ProjectEditor {
    var canCopy: Bool { !selectedClipIDs.isEmpty }
    var canPaste: Bool { ClipPasteboard.hasClips }

    func copySelection() {
        guard let clipboard = project.copyClips(selectedClipIDs) else { return }
        var files: [MediaItem.ID: URL] = [:]
        for item in clipboard.media {
            if let url = mediaResolver.url(for: item) { files[item.id] = url }
        }
        ClipPasteboard.write(PastedClips(clipboard: clipboard, files: files))
    }

    func cutSelection() {
        copySelection()
        deleteSelection()
    }

    /// Pastes clips at the playhead, selecting them. Media the project
    /// doesn't have is copied into it first: as it is, where its file can be
    /// found from here, such as one left in place on a Mac, else from the
    /// file it was copied from.
    func paste() {
        guard let pasted = ClipPasteboard.read() else { return }
        let time = playback.frames.snapped(playback.currentTime)
        let known = Set(project.media.map(\.id))
        let missing = pasted.clipboard.media.filter {
            !known.contains($0.id) && !mediaResolver.hasFile(for: $0, copiedFrom: pasted.files[$0.id])
        }
        guard !missing.isEmpty else { return paste(pasted.clipboard, at: time) }
        let files = missing.compactMap { item in pasted.files[item.id].map { (item.id, $0) } }
        Task {
            let imported = await importForPaste(files.map(\.1))
            var replacements: [MediaItem.ID: MediaItem] = [:]
            for (id, url) in files {
                if let item = imported[url] { replacements[id] = item }
            }
            paste(pasted.clipboard.replacingMedia(replacements), at: time)
        }
    }

    private func paste(_ clipboard: ClipClipboard, at time: CMTime) {
        var pasted: [Clip.ID] = []
        perform(String(localized: "Action.Paste")) { pasted = $0.pasteClips(clipboard, at: time) }
        timeline.selectedClipIDs = Set(pasted)
    }

    func duplicateSelection() {
        let ids = selectedClipIDs
        guard !ids.isEmpty else { return }
        var copies: [Clip.ID] = []
        perform(String(localized: "Action.Duplicate")) { copies = $0.duplicateClips(ids) }
        timeline.selectedClipIDs = Set(copies)
    }

    var canPasteAttributes: Bool { !selectedClipIDs.isEmpty && canPaste }

    /// Gives the selected clips some of the copied clip's settings.
    func pasteAttributes(_ attributes: ClipAttributes) {
        guard let source = ClipPasteboard.read()?.clipboard.items.first?.clip else { return }
        let ids = selectedClipIDs
        perform(String(localized: "Action.PasteAttributes")) { $0.pasteAttributes(attributes, from: source, to: ids) }
    }
}

extension ClipAttributes {
    /// The choices Paste Attributes offers, in order.
    static let choices: [(attributes: ClipAttributes, title: String)] = [
        (.all, String(localized: "Edit.PasteAttributes.All")),
        (.videoEffects, String(localized: "Edit.PasteAttributes.Effects")),
        (.transform, String(localized: "Edit.PasteAttributes.Transform")),
        (.audio, String(localized: "Edit.PasteAttributes.Audio")),
        (.speed, String(localized: "Edit.PasteAttributes.Speed")),
    ]
}
