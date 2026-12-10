import MontageEngine

/// Changes made to every selected clip at once, each one undo step.
extension ProjectEditor {
    /// The selected clips, when there's more than one, in timeline order.
    var inspectedClips: [(track: Track, clip: Clip)] {
        guard selectedClipIDs.count > 1 else { return [] }
        return project.tracks.flatMap { track in
            track.clips.filter { selectedClipIDs.contains($0.id) }.map { (track, $0) }
        }
    }

    /// Changes each of the clips, coalescing a slider's run of changes
    /// under `key` into one undo step.
    func changeClips(_ ids: [Clip.ID], _ actionName: String, coalescing key: String? = nil, _ change: (inout Clip) -> Void) {
        func apply() {
            perform(actionName) { project in
                for id in ids { project.updateClip(id, change) }
            }
        }
        if let key { coalescingChanges(key) { apply() } } else { apply() }
    }

    /// Adds a new effect of the kind to each of the clips.
    func addEffect(_ kind: Effect.Kind, toClips ids: [Clip.ID]) {
        perform(String(localized: "Inspector.Action.AddEffect")) { project in
            for id in ids { project.addEffect(Effect(kind), toClip: id) }
        }
    }

    /// Takes every effect the test picks off each of the clips.
    func removeEffects(fromClips ids: [Clip.ID], where test: (Effect) -> Bool) {
        perform(String(localized: "Inspector.Action.RemoveEffect")) { project in
            for id in ids { project.updateClip(id) { $0.effects.removeAll(where: test) } }
        }
    }
}
