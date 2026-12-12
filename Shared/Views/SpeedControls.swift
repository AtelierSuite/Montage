import MontageEngine
import SwiftUI

/// How fast the clips play, as a percentage with presets, whether the clips
/// after them move along as they get longer, and whether their sound keeps
/// its pitch.
struct SpeedControls: View {
    @Environment(ProjectEditor.self) private var editor
    let clipIDs: [Clip.ID]

    static let presets: [Double] = [10, 25, 50, 75, 100, 125, 150, 200, 400, 800]

    var body: some View {
        @Bindable var timeline = editor.timeline
        let clips = clipIDs.compactMap { editor.project.location(of: $0)?.clip }
        let percentages = Set(clips.map { ($0.speed.rate * 1000).rounded() / 10 })
        Section("Inspector.Speed") {
            LabeledContent("Inspector.Speed.Rate") {
                HStack(spacing: 6) {
                    TextField("Inspector.Speed.Rate", value: Binding {
                        percentages.count == 1 ? percentages.first : nil
                    } set: { value in
                        if let value { editor.setSpeed(percent: value, ofClips: clipIDs) }
                    }, format: .number.precision(.fractionLength(0...1)), prompt: Text("Inspector.Mixed"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 70)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    Text(verbatim: "%")
                        .foregroundStyle(.secondary)
                    Menu {
                        ForEach(Self.presets, id: \.self) { preset in
                            Button {
                                editor.setSpeed(percent: preset, ofClips: clipIDs)
                            } label: {
                                Text(verbatim: "\(preset.formatted(.number))%")
                            }
                        }
                    } label: {
                        Label("Inspector.Speed.Presets", systemImage: "speedometer")
                            .labelStyle(.iconOnly)
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            Toggle("Inspector.Speed.Ripple", isOn: $timeline.speedRipples)
            Toggle("Inspector.Speed.PreservesPitch", isOn: Binding {
                clips.allSatisfy(\.preservesPitch)
            } set: { editor.setPreservesPitch($0, ofClips: clipIDs) })
        }
    }
}
