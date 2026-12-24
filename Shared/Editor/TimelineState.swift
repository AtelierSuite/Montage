import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
import Observation

/// What the timeline is showing and how it edits, kept with the editor so
/// the inspector, the menus and the toolbars all see the same: above all,
/// which clips are selected.
///
/// None of it is part of the project, so none of it is undone or saved.
@MainActor
@Observable
final class TimelineState {
    /// The clips selected on the timeline, for the inspector and the edit
    /// commands to act on. IDs of clips since taken off the timeline can
    /// linger; `ProjectEditor.selectedClipIDs` leaves them out.
    var selectedClipIDs: Set<Clip.ID> = [] {
        // Another clip's handles, or none, take the place of a mask's.
        didSet {
            guard selectedClipIDs != oldValue else { return }
            editedMaskEffectID = nil
            if !selectedClipIDs.isEmpty {
                selectedTransitionID = nil
                selectedMarkerID = nil
                selectedCaptionID = nil
            }
        }
    }
    /// The transition selected on the timeline, for the inspector and
    /// Delete to act on. Selecting clips lets go of it.
    var selectedTransitionID: ClipTransition.ID? {
        didSet {
            if selectedTransitionID != nil {
                selectedMarkerID = nil
                selectedCaptionID = nil
            }
        }
    }
    /// The marker selected in the ruler, for the inspector and Delete.
    var selectedMarkerID: Marker.ID? {
        didSet { if selectedMarkerID != nil { selectedCaptionID = nil } }
    }
    /// The caption selected in the lane under the ruler, for the inspector
    /// and Delete.
    var selectedCaptionID: Caption.ID?
    /// Captions asked for to be read from a file or written to one, which
    /// the timeline puts up the panel for.
    var captionFileRequest: CaptionFileRequest?
    /// Whether tapping a clip adds it to the selection, or takes it out,
    /// rather than selecting it alone. A modifier key does the same on a Mac.
    var selectsMultiple = false
    /// Whether drags snap to the playhead, markers and clip edges.
    var isSnapping = true
    /// How dragging a clip's edge treats the clips after it.
    var trimStyle = TrimStyle.trim
    /// Whether a clip made longer by slowing it down moves the clips after
    /// it along, rather than stopping at the next one.
    var speedRipples = false
    /// Whether rippling takes time out of, or adds it to, every track that
    /// isn't locked, so they all stay in sync, rather than only the edited
    /// track.
    var syncsTracks = false
    /// How far apart, in points, the timeline draws each second.
    var pointsPerSecond = 60.0
    /// The range marked with I and O, for playing or acting on a part of
    /// the timeline. Either end can be marked without the other.
    var markedIn: CMTime?
    var markedOut: CMTime?
    /// The effect of the selected clip whose mask the preview has handles
    /// for, in place of the clip's own.
    var editedMaskEffectID: Effect.ID?
    /// The text clip whose words are being typed into in the preview, in
    /// place of its handles. `ProjectEditor.beginEditingText` starts it.
    var editedTextClipID: Clip.ID?
    /// The last tap on the preview's picture, to tell a double tap by.
    @ObservationIgnored var lastPictureTap: PictureTap?
    /// Whether media dragged from the library has been taken out of it, for
    /// the editor to give the timeline room to take it.
    var isDraggingMedia = false
    /// The media last picked up from the library, for the timeline to show
    /// where it would go before it's dropped, which is the only time a
    /// drop's own items can be read.
    @ObservationIgnored var draggedMediaIDs: [MediaItem.ID] = []
    /// Settings matching the first video put on an empty timeline, offered
    /// until they're taken or turned down.
    var suggestedSettings: ProjectSettings?
    /// The media the library is to show and select, until it has.
    var revealedMediaID: MediaItem.ID?

    /// How far the timeline zooms in and out.
    static let zoomRange = 2.0...2400.0

    /// Zooms in (above 1) or out (below 1) by a factor.
    func zoom(by factor: Double) {
        pointsPerSecond = min(max(pointsPerSecond * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }
}

/// A tap on the preview's picture: when, and where in the frame.
struct PictureTap {
    var date: Date
    var point: CGPoint
}
