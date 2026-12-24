import Foundation
import MontageEngine

/// What a clip's menu on the timeline offers, the same on a Mac and on iOS.
struct ClipMenuAction: Identifiable {
    enum ID {
        case split, freezeFrame, detachAudio, addCrossDissolve, link, copy, cut, duplicate, revealInLibrary, delete, rippleDelete
    }

    let id: ID
    let title: String
    let systemImage: String
    var isEnabled = true
    var isDestructive = false
    let perform: @MainActor () -> Void
}

extension ProjectEditor {
    /// The clips an action on a clip is for: the selection if it's part of
    /// it, else the clip alone.
    private func clipsActedOn(by id: Clip.ID) -> Set<Clip.ID> {
        let selected = selectedClipIDs
        return selected.contains(id) ? selected : [id]
    }

    /// The actions for a clip's menu, in sections, acting on the selection
    /// when the clip is part of it and on the clip alone when not.
    func clipMenuActions(for id: Clip.ID) -> [[ClipMenuAction]] {
        let targets = clipsActedOn(by: id)
        let mediaID = project.tracks.lazy.compactMap { $0.clip(id: id) }.first?.mediaID
        return [
            [
                ClipMenuAction(id: .split, title: String(localized: "Edit.Split"), systemImage: "scissors",
                               isEnabled: canSplit(selecting: targets),
                               perform: { [weak self] in self?.act(on: id) { $0.splitAtPlayhead() } }),
                ClipMenuAction(id: .freezeFrame, title: String(localized: "Edit.AddFreezeFrame"), systemImage: "snowflake",
                               isEnabled: canAddFreezeFrame(selecting: targets),
                               perform: { [weak self] in self?.act(on: id) { $0.addFreezeFrame() } }),
                ClipMenuAction(id: .detachAudio, title: String(localized: "Edit.DetachAudio"), systemImage: "waveform",
                               isEnabled: canDetachAudio(selecting: targets),
                               perform: { [weak self] in self?.act(on: id) { $0.detachAudio() } }),
                ClipMenuAction(id: .addCrossDissolve, title: String(localized: "Edit.AddCrossDissolve"),
                               systemImage: "square.split.diagonal", isEnabled: canAddTransition(selecting: targets),
                               perform: { [weak self] in self?.act(on: id) { $0.addCrossDissolve() } }),
                project.areLinked(targets)
                    ? ClipMenuAction(id: .link, title: String(localized: "Edit.Unlink"), systemImage: "link.badge.plus",
                                     perform: { [weak self] in self?.act(on: id) { $0.unlinkSelection() } })
                    : ClipMenuAction(id: .link, title: String(localized: "Edit.Link"), systemImage: "link",
                                     isEnabled: targets.count > 1,
                                     perform: { [weak self] in self?.act(on: id) { $0.linkSelection() } }),
            ],
            [
                ClipMenuAction(id: .copy, title: String(localized: "Edit.Copy"), systemImage: "doc.on.doc",
                               perform: { [weak self] in self?.act(on: id) { $0.copySelection() } }),
                ClipMenuAction(id: .cut, title: String(localized: "Edit.Cut"), systemImage: "scissors",
                               perform: { [weak self] in self?.act(on: id) { $0.cutSelection() } }),
                ClipMenuAction(id: .duplicate, title: String(localized: "Edit.Duplicate"), systemImage: "plus.square.on.square",
                               perform: { [weak self] in self?.act(on: id) { $0.duplicateSelection() } }),
            ],
            [
                ClipMenuAction(id: .revealInLibrary, title: String(localized: "Timeline.Clip.RevealInLibrary"),
                               systemImage: "photo.on.rectangle.angled", isEnabled: mediaID != nil,
                               perform: { [weak self] in if let mediaID { self?.revealInLibrary(mediaID) } }),
            ],
            [
                ClipMenuAction(id: .delete, title: String(localized: "Edit.Delete"), systemImage: "trash",
                               isDestructive: true, perform: { [weak self] in self?.act(on: id) { $0.deleteSelection() } }),
                ClipMenuAction(id: .rippleDelete, title: String(localized: "Edit.RippleDelete"), systemImage: "delete.backward",
                               isDestructive: true, perform: { [weak self] in self?.act(on: id) { $0.deleteSelection(ripple: true) } }),
            ],
        ]
    }

    /// Selects the clip alone unless it's part of the selection, then acts.
    private func act(on id: Clip.ID, _ action: (ProjectEditor) -> Void) {
        if !selectedClipIDs.contains(id) { select(id) }
        action(self)
    }

    /// Shows and selects media in the library, bringing the library into
    /// sight.
    func revealInLibrary(_ mediaID: MediaItem.ID) {
        timeline.revealedMediaID = mediaID
        showLibrary()
    }
}
