import CoreMedia
import MontageEngine
import SwiftUI

/// A clip, as the inspector edits its own settings (where it sits, and how
/// its text or shape looks), read and set at the playhead.
@MainActor
struct ClipEditing {
    let editor: ProjectEditor
    let clip: Clip
    /// What the changes are called as undo steps.
    var actionName = String(localized: "Inspector.Action.ChangeClip")

    var time: CMTime { editor.clipTime(in: clip) }

    /// Edits one of the clip's keyframeable parameters.
    func parameter<Value>(_ keyPath: WritableKeyPath<Clip, MontageEngine.Animatable<Value>>) -> ParameterEditing<Value> {
        let editor = editor
        let clipID = clip.id
        let actionName = actionName
        return ParameterEditing(
            parameter: clip[keyPath: keyPath], time: time, canKeyframe: editor.isPlayheadOn(clip),
            change: { parameter, continuously in
                editor.changeClip(clipID, actionName, continuously: continuously) { $0[keyPath: keyPath] = parameter }
            },
            endChange: { editor.endGesture() }
        )
    }

    /// A binding to a setting that isn't keyframed, each change an undo step.
    func binding<Value>(_ keyPath: WritableKeyPath<Clip, Value>) -> Binding<Value> {
        let editor = editor
        let clip = clip
        let actionName = actionName
        return Binding {
            clip[keyPath: keyPath]
        } set: { value in
            editor.changeClip(clip.id, actionName) { $0[keyPath: keyPath] = value }
        }
    }

    /// Changes the clip at once, or as part of a drag that `endGesture` finishes.
    func change(continuously: Bool = false, _ change: (inout Clip) -> Void) {
        editor.changeClip(clip.id, actionName, continuously: continuously, change)
    }
}
