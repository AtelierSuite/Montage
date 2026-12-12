import MontageEngine
import SwiftUI

/// How much of a video clip's picture is cut away at each edge, and how
/// soft the cut is, each shown and set at the playhead with a diamond to
/// keyframe it.
struct CropControls: View {
    @Environment(ProjectEditor.self) private var editor
    let clip: Clip

    var body: some View {
        let editing = ClipEditing(editor: editor, clip: clip)
        Section {
            ParameterSlider("Inspector.Crop.Left", editing.parameter(\.crop.left), in: 0...1, format: ParameterFormat.percent)
            ParameterSlider("Inspector.Crop.Right", editing.parameter(\.crop.right), in: 0...1, format: ParameterFormat.percent)
            ParameterSlider("Inspector.Crop.Top", editing.parameter(\.crop.top), in: 0...1, format: ParameterFormat.percent)
            ParameterSlider("Inspector.Crop.Bottom", editing.parameter(\.crop.bottom), in: 0...1, format: ParameterFormat.percent)
            ParameterSlider("Inspector.Crop.Softness", editing.parameter(\.crop.softness), in: 0...0.25,
                            format: ParameterFormat.percent)
            Button("Inspector.Crop.Reset", systemImage: "arrow.counterclockwise") {
                editor.changeClip(clip.id, String(localized: "Inspector.Crop.Reset")) { $0.crop = ClipCrop() }
            }
            .disabled(clip.crop.isEmpty)
        } header: {
            Text("Inspector.Crop")
        }
    }
}
