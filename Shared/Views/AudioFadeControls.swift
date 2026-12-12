import CoreMedia
import MontageEngine
import SwiftUI

/// How long the clips' sound takes to fade in at their start and out at
/// their end.
struct AudioFadeControls: View {
    @Environment(ProjectEditor.self) private var editor
    let clipIDs: [Clip.ID]

    var body: some View {
        let clips = clipIDs.compactMap { editor.project.location(of: $0)?.clip }
        let longest = min(clips.map(\.duration.seconds).min() ?? 0, 10)
        if longest > 0 {
            fade("Inspector.Audio.FadeIn", edge: .start, values: clips.map(\.audioFadeIn.seconds), maximum: longest)
            fade("Inspector.Audio.FadeOut", edge: .end, values: clips.map(\.audioFadeOut.seconds), maximum: longest)
        }
    }

    private func fade(_ title: LocalizedStringKey, edge: ClipEdge, values: [Double], maximum: Double) -> some View {
        let isMixed = Set(values.map { ($0 * 100).rounded() }).count > 1
        let value = values.first ?? 0
        return LabeledContent {
            HStack {
                Slider(value: Binding {
                    min(value, maximum)
                } set: { editor.setAudioFade(edge, seconds: $0, ofClips: clipIDs) }, in: 0...maximum)
                Text(verbatim: isMixed ? String(localized: "Inspector.Mixed") : String(format: "%.1f s", value))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }
}
