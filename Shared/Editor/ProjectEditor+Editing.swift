import CoreMedia
import Foundation
import MontageEngine

/// The selection, and the edits that act on it or at the playhead, shared by
/// the timeline, its keyboard shortcuts, the toolbars and the menus.
extension ProjectEditor {
    // MARK: - Selection

    /// The selected clips that are still on the timeline. This is what the
    /// inspector and the edit commands act on.
    var selectedClipIDs: Set<Clip.ID> {
        let selected = timeline.selectedClipIDs
        guard !selected.isEmpty else { return [] }
        return Set(project.tracks.flatMap(\.clips).map(\.id).filter(selected.contains))
    }

    /// The selected clips, in track and then timeline order.
    var selectedClips: [Clip] {
        let selected = timeline.selectedClipIDs
        return project.tracks.flatMap(\.clips).filter { selected.contains($0.id) }
    }

    /// The one selected clip, for the inspector to show, or nil when there
    /// are none or several.
    var selectedClip: Clip? {
        let clips = selectedClips
        return clips.count == 1 ? clips[0] : nil
    }

    /// Selects a clip, alone or, `extending`, along with the rest, where
    /// selecting it again takes it out.
    func select(_ id: Clip.ID, extending: Bool = false) {
        guard !project.isClipLocked(id) else { return }
        let ids = project.includingLinked([id]).filter { !project.isClipLocked($0) }
        if extending {
            if timeline.selectedClipIDs.contains(id) {
                timeline.selectedClipIDs.subtract(ids)
            } else {
                timeline.selectedClipIDs.formUnion(ids)
            }
        } else {
            timeline.selectedClipIDs = ids
        }
    }

    func selectAllClips() {
        timeline.selectedClipIDs = Set(project.tracks.filter { !$0.isLocked }.flatMap(\.clips).map(\.id))
    }

    func deselectAll() {
        timeline.selectedClipIDs = []
        timeline.selectedTransitionID = nil
        timeline.selectedMarkerID = nil
        timeline.selectedCaptionID = nil
    }

    // MARK: - Splitting

    /// The start of the frame the playhead shows: where edits at the
    /// playhead go, so they stay on the frame grid while playing, when the
    /// player's time falls between frames.
    private var playheadFrame: CMTime {
        playback.frames.snapped(playback.currentTime)
    }

    /// The clips Split cuts: the selected clips under the playhead, or every
    /// clip under it if none of those is selected.
    private var clipsToSplit: Set<Clip.ID> { clipsToSplit(selecting: timeline.selectedClipIDs) }

    private func clipsToSplit(selecting selection: Set<Clip.ID>) -> Set<Clip.ID> {
        let time = playheadFrame
        let minimum = project.minimumClipDuration
        let under = project.tracks.filter { !$0.isLocked }.flatMap(\.clips).filter {
            time >= $0.timelineStart + minimum && time <= $0.timelineRange.end - minimum
        }
        let selected = under.filter { selection.contains($0.id) }
        return Set((selected.isEmpty ? under : selected).map(\.id))
    }

    var canSplit: Bool { !clipsToSplit.isEmpty }

    /// Whether Split would cut anything with these clips selected.
    func canSplit(selecting selection: Set<Clip.ID>) -> Bool { !clipsToSplit(selecting: selection).isEmpty }

    /// Cuts the clips under the playhead in two there.
    func splitAtPlayhead() {
        let ids = clipsToSplit
        guard !ids.isEmpty else { return }
        let time = playheadFrame
        perform(String(localized: "Action.Split")) { $0.splitClips(ids, at: time) }
    }

    /// How long a freeze frame is when it's added; it can be trimmed after.
    private static let freezeFrameDuration = CMTime(value: 2, timescale: 1)

    /// The clip a freeze frame is taken from: a selected one under the
    /// playhead, or else the one in front there.
    private func clipToFreeze(selecting selection: Set<Clip.ID>) -> Clip.ID? {
        let time = playheadFrame
        let under = project.tracks.flatMap(\.clips).map(\.id).filter { project.canFreezeFrame(ofClip: $0, at: time) }
        return under.last(where: selection.contains) ?? under.last
    }

    var canAddFreezeFrame: Bool { canAddFreezeFrame(selecting: selectedClipIDs) }

    func canAddFreezeFrame(selecting selection: Set<Clip.ID>) -> Bool { clipToFreeze(selecting: selection) != nil }

    /// Holds the frame under the playhead, moving what follows along.
    func addFreezeFrame() {
        guard let id = clipToFreeze(selecting: selectedClipIDs) else { return }
        let time = playheadFrame
        let syncsTracks = timeline.syncsTracks
        var added: Clip.ID?
        perform(String(localized: "Action.AddFreezeFrame")) {
            added = $0.addFreezeFrame(ofClip: id, at: time, lasting: Self.freezeFrameDuration, syncingTracks: syncsTracks)
        }
        if let added { select(added) }
    }

    // MARK: - Deleting

    var canDelete: Bool {
        !selectedClipIDs.isEmpty || selectedTransition != nil || selectedMarker != nil || selectedCaption != nil
    }

    /// Takes the selected clips off the timeline; `ripple` closes up the
    /// gaps they leave. With no clips selected, takes off the selected
    /// transition, marker or caption.
    func deleteSelection(ripple: Bool = false) {
        let ids = selectedClipIDs
        guard !ids.isEmpty else {
            if selectedTransition != nil {
                removeSelectedTransition()
            } else if let caption = selectedCaption {
                removeCaptions([caption.id])
            } else {
                removeSelectedMarker()
            }
            return
        }
        let name = String(localized: ripple ? "Action.RippleDelete" : "Action.Delete")
        perform(name) { project in
            if ripple { project.rippleDeleteClips(ids, syncingTracks: timeline.syncsTracks) } else { project.removeClips(ids) }
        }
        deselectAll()
    }

    // MARK: - Detaching audio

    var canDetachAudio: Bool { canDetachAudio(selecting: selectedClipIDs) }

    func canDetachAudio(selecting selection: Set<Clip.ID>) -> Bool {
        selection.contains { project.canDetachAudio(from: $0) }
    }

    /// Splits the sound off each selected video clip that has it, selecting
    /// the audio clips along with the video.
    func detachAudio() {
        let ids = selectedClipIDs.filter { project.canDetachAudio(from: $0) }
        guard !ids.isEmpty else { return }
        var detached: [Clip.ID] = []
        perform(String(localized: "Action.DetachAudio")) { project in
            detached = ids.compactMap { project.detachAudio(from: $0) }
        }
        timeline.selectedClipIDs.formUnion(detached)
    }

    // MARK: - Linking

    var canUnlink: Bool { project.areLinked(selectedClipIDs) }
    var canLink: Bool { selectedClipIDs.count > 1 && !canUnlink }

    func unlinkSelection() {
        let ids = selectedClipIDs
        perform(String(localized: "Action.Unlink")) { $0.unlinkClips(ids) }
    }

    func linkSelection() {
        let ids = selectedClipIDs
        perform(String(localized: "Action.Link")) { $0.linkClips(ids) }
    }

    // MARK: - Tracks

    /// Names a track, or with a blank name, takes its name away.
    func renameTrack(_ id: Track.ID, to name: String) {
        perform(String(localized: "Action.RenameTrack")) { $0.renameTrack(id, to: name) }
    }

    func removeTrack(_ id: Track.ID) {
        perform(String(localized: "Action.RemoveTrack")) { $0.removeTrack(id) }
    }

    func removeEmptyTracks() {
        perform(String(localized: "Action.RemoveEmptyTracks")) { $0.removeEmptyTracks() }
    }

    var hasEmptyTracks: Bool { project.tracks.contains { $0.clips.isEmpty } }

    /// Moves a track up (a positive offset) or down the timeline as it's
    /// shown: for video, up a layer; for audio, which is listed top down,
    /// back a row.
    func moveTrackUp(_ id: Track.ID, _ up: Bool) {
        perform(String(localized: "Action.MoveTrack")) { $0.moveTrack(id, by: trackOffset(id, up: up)) }
    }

    func canMoveTrackUp(_ id: Track.ID, _ up: Bool) -> Bool {
        project.canMoveTrack(id, by: trackOffset(id, up: up))
    }

    private func trackOffset(_ id: Track.ID, up: Bool) -> Int {
        let isVideo = project.tracks.first { $0.id == id }?.kind == .video
        return isVideo == up ? 1 : -1
    }

    func setTrackLocked(_ id: Track.ID, _ isLocked: Bool) {
        perform(String(localized: isLocked ? "Action.LockTrack" : "Action.UnlockTrack")) { $0.setTrackLocked(id, isLocked) }
        if isLocked, let track = project.tracks.first(where: { $0.id == id }) {
            timeline.selectedClipIDs.subtract(track.clips.map(\.id))
        }
    }

    func setTrackSolo(_ id: Track.ID, _ isSolo: Bool) {
        perform(String(localized: isSolo ? "Action.SoloTrack" : "Action.UnsoloTrack")) { $0.setTrackSolo(id, isSolo) }
    }

    /// The tracks the selected clips are on, for the menus' track commands.
    var selectedTrackIDs: Set<Track.ID> {
        let selected = selectedClipIDs
        return Set(project.tracks.filter { $0.clips.contains { selected.contains($0.id) } }.map(\.id))
    }

    /// The video tracks the selected clips are on: those that can be hidden.
    var selectedVideoTrackIDs: Set<Track.ID> {
        let ids = selectedTrackIDs
        return Set(project.tracks.filter { $0.kind == .video && ids.contains($0.id) }.map(\.id))
    }

    /// Whether every one of the tracks is hidden, or muted.
    func areTracksHidden(_ ids: Set<Track.ID>) -> Bool {
        !ids.isEmpty && project.tracks.filter { ids.contains($0.id) }.allSatisfy(\.isHidden)
    }

    func areTracksMuted(_ ids: Set<Track.ID>) -> Bool {
        !ids.isEmpty && project.tracks.filter { ids.contains($0.id) }.allSatisfy(\.isMuted)
    }

    /// Hides or shows tracks' pictures, as one undo step.
    func setTracksHidden(_ ids: Set<Track.ID>, _ isHidden: Bool) {
        guard !ids.isEmpty else { return }
        perform(String(localized: isHidden ? "Action.HideTrack" : "Action.ShowTrack")) { project in
            for id in ids { project.setTrackHidden(id, isHidden) }
        }
    }

    /// Mutes or unmutes tracks' sound, as one undo step.
    func setTracksMuted(_ ids: Set<Track.ID>, _ isMuted: Bool) {
        guard !ids.isEmpty else { return }
        perform(String(localized: isMuted ? "Action.MuteTrack" : "Action.UnmuteTrack")) { project in
            for id in ids { project.setTrackMuted(id, isMuted) }
        }
    }

    // MARK: - Marking

    /// Marks the playhead's time.
    func addMarkerAtPlayhead() {
        let time = playheadFrame
        perform(String(localized: "Action.AddMarker")) { $0.addMarker(at: time) }
    }

    /// Marks the start of a range at the playhead, letting go of an end
    /// marked before it.
    func markIn() {
        let time = playheadFrame
        timeline.markedIn = time
        if let out = timeline.markedOut, out <= time { timeline.markedOut = nil }
    }

    /// Marks the end of a range at the playhead, letting go of a start
    /// marked after it.
    func markOut() {
        let time = playheadFrame
        timeline.markedOut = time
        if let markedIn = timeline.markedIn, markedIn >= time { timeline.markedIn = nil }
    }

    func clearMarkedRange() {
        timeline.markedIn = nil
        timeline.markedOut = nil
    }

    /// The range marked with I and O: from the start without an in point,
    /// to the end without an out point. Nil with neither marked.
    var markedRange: CMTimeRange? {
        guard timeline.markedIn != nil || timeline.markedOut != nil else { return nil }
        let start = timeline.markedIn ?? .zero
        let end = timeline.markedOut ?? project.duration
        return end > start ? CMTimeRange(start: start, end: end) : nil
    }

    /// Takes the marked range out of every track that isn't locked; with
    /// `ripple`, closing the gap.
    func deleteMarkedRange(ripple: Bool) {
        guard let range = markedRange else { return }
        perform(String(localized: ripple ? "Action.RippleDeleteRange" : "Action.DeleteRange")) {
            $0.removeRange(range, ripple: ripple)
        }
        if ripple { timeline.markedOut = range.start == .zero ? nil : timeline.markedOut.map { _ in range.start } }
        deselectAll()
    }

    /// Plays the marked range, once or over and over.
    func playMarkedRange(loops: Bool) {
        guard let range = markedRange else { return }
        playback.play(range: range, loops: loops)
    }
}
