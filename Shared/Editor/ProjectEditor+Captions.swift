import CoreMedia
import Foundation
import MontageEngine
import MontageFormats

/// Captions to read from a file, write to one, or make from speech.
enum CaptionFileRequest: Equatable {
    case read
    case generate
    case write(CaptionFile)
}

/// Selecting, adding, timing and styling the project's captions.
extension ProjectEditor {
    /// How long a new caption shows, if there's room for it.
    private static let newCaptionDuration = CMTime(value: 2, timescale: 1)

    var selectedCaption: Caption? {
        timeline.selectedCaptionID.flatMap { project.captions.caption(id: $0) }
    }

    /// Selects a caption alone, letting go of anything else.
    func selectCaption(_ id: Caption.ID) {
        deselectAll()
        timeline.selectedCaptionID = id
    }

    /// Selects a caption, moving the playhead onto it unless it's there.
    func goToCaption(_ caption: Caption) {
        if !caption.timelineRange.containsTime(playback.currentTime) { playback.seek(to: caption.timelineRange.start) }
        selectCaption(caption.id)
    }

    /// Whether there's room for a caption at the playhead.
    var canAddCaption: Bool {
        playback.hasContent && project.captions.caption(at: insertionTime) == nil
    }

    /// Adds a caption at the playhead, up to the next one, and selects it.
    func addCaption() {
        guard canAddCaption else { return }
        let start = insertionTime
        var end = start + Self.newCaptionDuration
        if let next = project.captions.captions.first(where: { $0.timelineRange.start > start }) {
            end = min(end, next.timelineRange.start)
        }
        let caption = Caption(timelineRange: CMTimeRange(start: start, end: end), text: String(localized: "Caption.Default"))
        perform(String(localized: "Action.AddCaption")) { $0.captions.insert([caption]) }
        selectCaption(caption.id)
    }

    func removeCaptions(_ ids: Set<Caption.ID>) {
        guard !ids.isEmpty else { return }
        perform(String(localized: "Action.RemoveCaption")) { $0.captions.remove(ids) }
        if let selected = timeline.selectedCaptionID, ids.contains(selected) { timeline.selectedCaptionID = nil }
    }

    func removeAllCaptions() {
        perform(String(localized: "Action.RemoveCaptions")) { $0.captions.removeAll() }
        timeline.selectedCaptionID = nil
    }

    func setCaptionText(_ text: String, of id: Caption.ID) {
        coalescingChanges("Caption.Text.\(id)") {
            perform(String(localized: "Action.ChangeCaption")) { $0.captions.setText(text, of: id) }
        }
    }

    /// Moves a caption, or one edge of it, by whole frames.
    func nudgeCaption(_ id: Caption.ID, edge: ClipEdge? = nil, byFrames count: Int64) {
        guard let range = project.captions.caption(id: id)?.timelineRange else { return }
        let minimum = playback.frames.frameDuration
        let offset = CMTimeMultiply(minimum, multiplier: Int32(count))
        let changed = switch edge {
        case nil: CMTimeRange(start: max(.zero, range.start + offset), duration: range.duration)
        case .start: CMTimeRange(start: min(max(.zero, range.start + offset), range.end - minimum), end: range.end)
        case .end: CMTimeRange(start: range.start, end: max(range.end + offset, range.start + minimum))
        }
        coalescingChanges("Caption.Time.\(id)") {
            perform(String(localized: edge == nil ? "Action.MoveCaption" : "Action.TrimCaption")) {
                $0.captions.setRange(changed, of: id, minimum: minimum)
            }
        }
    }

    /// Changes how every caption looks: at once, or as part of a drag that
    /// `endGesture` finishes.
    func changeCaptions(continuously: Bool = false, _ change: (inout CaptionTrack) -> Void) {
        let name = String(localized: "Action.ChangeCaptions")
        if continuously {
            if gestureActionName != name { beginGesture(name) }
            updateGesture { change(&$0.captions) }
        } else {
            perform(name) { change(&$0.captions) }
        }
    }

    // MARK: - Speech

    /// Puts captions of what's said on the timeline in place of the
    /// project's own.
    func generateCaptions(in language: Locale, progress: @escaping @Sendable (SpeechTranscription.Progress) -> Void) async throws {
        let source = try await makeRenderSource()(RenderContext(captions: .none))
        let words = try await SpeechTranscription.words(in: source, language: language, progress: progress)
        try Task.checkCancellation()
        let captions = SpokenCaptions.captions(from: words, frames: playback.frames)
        guard !captions.isEmpty else { throw SpeechTranscription.Failure.nothingSaid }
        perform(String(localized: "Action.GenerateCaptions")) { project in
            project.captions.removeAll()
            project.captions.insert(captions)
        }
        timeline.selectedCaptionID = nil
    }

    // MARK: - Files

    /// Puts the captions in a file in place of the project's own.
    func importCaptions(from url: URL) throws {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        let captions = try CaptionFile.read(Data(contentsOf: url), frames: playback.frames)
        perform(String(localized: "Action.ImportCaptions")) { project in
            project.captions.removeAll()
            project.captions.insert(captions)
        }
        timeline.selectedCaptionID = nil
    }
}
