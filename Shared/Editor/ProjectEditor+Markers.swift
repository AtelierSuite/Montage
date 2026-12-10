import CoreMedia
import Foundation
import MontageEngine

/// Selecting, changing and going to the timeline's markers.
extension ProjectEditor {
    var selectedMarker: Marker? {
        timeline.selectedMarkerID.flatMap { project.marker(id: $0) }
    }

    /// Selects a marker alone, letting go of clips and transitions.
    func selectMarker(_ id: Marker.ID) {
        timeline.selectedClipIDs = []
        timeline.selectedTransitionID = nil
        timeline.selectedMarkerID = id
    }

    func removeSelectedMarker() {
        guard let id = selectedMarker?.id else { return }
        removeMarkers([id])
    }

    func removeMarkers(_ ids: Set<Marker.ID>) {
        guard !ids.isEmpty else { return }
        perform(String(localized: "Action.RemoveMarker")) { $0.removeMarkers(ids) }
        if let selected = timeline.selectedMarkerID, ids.contains(selected) { timeline.selectedMarkerID = nil }
    }

    func renameMarker(_ id: Marker.ID, to name: String) {
        coalescingChanges("Marker.Name.\(id)") {
            perform(String(localized: "Action.RenameMarker")) { $0.renameMarker(id, to: name) }
        }
    }

    func setMarkerColor(_ id: Marker.ID, _ color: MarkerColor) {
        perform(String(localized: "Action.ChangeMarker")) { $0.setMarkerColor(id, color) }
    }

    /// Moves a marker as part of a drag, which `endGesture` finishes.
    func dragMarker(_ id: Marker.ID, to time: CMTime) {
        let actionName = String(localized: "Action.MoveMarker")
        if gestureActionName != actionName { beginGesture(actionName) }
        updateGesture { $0.moveMarker(id, to: time) }
    }

    // MARK: - Going to markers

    private var markerSearchTime: CMTime { playback.frames.snapped(playback.currentTime) }

    var nextMarker: Marker? { project.marker(after: markerSearchTime) }
    var previousMarker: Marker? { project.marker(before: markerSearchTime) }

    func goToNextMarker() {
        if let marker = nextMarker { goToMarker(marker) }
    }

    func goToPreviousMarker() {
        if let marker = previousMarker { goToMarker(marker) }
    }

    /// Moves the playhead to a marker and selects it.
    func goToMarker(_ marker: Marker) {
        playback.seek(to: marker.time)
        selectMarker(marker.id)
    }
}
