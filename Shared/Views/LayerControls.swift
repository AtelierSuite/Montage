import CoreMedia
import MontageEngine
import SwiftUI

/// A video clip as a layer of the picture: how it's fitted into the frame,
/// a pan and zoom for stills, where it sits in the frame, how big and how
/// turned it is, how see-through, and how it mixes with the layers under it. Each value is shown, and set, at the playhead, with a
/// diamond to keyframe it.
struct LayerControls: View {
    @Environment(ProjectEditor.self) private var editor
    let clip: Clip

    var body: some View {
        let editing = ClipEditing(editor: editor, clip: clip, actionName: String(localized: "Inspector.Action.ChangeLayer"))
        if editor.skipReason(for: clip.id) == .tooManyLayers {
            Section {
                Label("Inspector.Layer.TooManyLayers", systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.callout)
            }
        }
        Section {
            if !clip.content.isGenerated {
                Picker("Inspector.Fit", selection: editing.binding(\.fit)) {
                    ForEach(FrameFit.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
            }
            if editor.project.mediaItem(id: clip.mediaID)?.kind == .image {
                Toggle("Inspector.KenBurns", isOn: editing.binding(\.hasKenBurnsToggle))
            }
            let position = editing.parameter(\.transform.position)
            ParameterSlider("Inspector.Layer.X", position, in: -0.5...1.5, format: ParameterFormat.percent,
                            component: { Double($0.x) }, setComponent: { $0.x = $1 })
            ParameterSlider("Inspector.Layer.Y", position, in: -0.5...1.5, format: ParameterFormat.percent,
                            component: { Double($0.y) }, setComponent: { $0.y = $1 })
            ParameterSlider("Inspector.Layer.Scale", editing.parameter(\.transform.scale), in: ClipTransform.scaleRange.lowerBound...4,
                            format: ParameterFormat.percent)
            ParameterSlider("Inspector.Layer.Rotation", editing.parameter(\.transform.rotation), in: -180...180,
                            format: ParameterFormat.degrees)
            ParameterSlider("Inspector.Layer.Opacity", editing.parameter(\.opacity), in: 0...1, format: ParameterFormat.percent)
            Picker("Inspector.Layer.BlendMode", selection: editing.binding(\.blendMode)) {
                ForEach(MontageEngine.BlendMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Button("Inspector.Layer.Reset", systemImage: "arrow.counterclockwise") {
                editor.changeClip(clip.id, String(localized: "Inspector.Action.ResetTransform")) { $0.transform = ClipTransform() }
            }
            .disabled(clip.transform == ClipTransform())
        } header: {
            Text("Inspector.Layer")
        }
    }
}

extension Clip {
    /// The pan and zoom, as a switch: on puts it on, off takes it off.
    var hasKenBurnsToggle: Bool {
        get { hasKenBurns }
        set { newValue ? applyKenBurns() : removeKenBurns() }
    }
}

extension MontageEngine.BlendMode {
    /// The mode's name, as the inspector lists it.
    var title: LocalizedStringKey {
        switch self {
        case .normal: "BlendMode.Normal"
        case .multiply: "BlendMode.Multiply"
        case .screen: "BlendMode.Screen"
        case .overlay: "BlendMode.Overlay"
        case .softLight: "BlendMode.SoftLight"
        case .hardLight: "BlendMode.HardLight"
        case .darken: "BlendMode.Darken"
        case .lighten: "BlendMode.Lighten"
        case .colorDodge: "BlendMode.ColorDodge"
        case .colorBurn: "BlendMode.ColorBurn"
        case .difference: "BlendMode.Difference"
        case .exclusion: "BlendMode.Exclusion"
        case .add: "BlendMode.Add"
        case .hue: "BlendMode.Hue"
        case .saturation: "BlendMode.Saturation"
        case .color: "BlendMode.Color"
        case .luminosity: "BlendMode.Luminosity"
        }
    }
}
