import MontageEngine
import SwiftUI

/// How fast the clips play, as a percentage with presets, how that changes
/// through them, whether they play backwards, whether the clips after them
/// move along as they get longer, and whether their sound keeps its pitch.
struct SpeedControls: View {
    @Environment(ProjectEditor.self) private var editor
    let clipIDs: [Clip.ID]

    static let presets: [Double] = [10, 25, 50, 75, 100, 125, 150, 200, 400, 800]

    var body: some View {
        @Bindable var timeline = editor.timeline
        let clips = clipIDs.compactMap { editor.project.location(of: $0)?.clip }
        let percentages = Set(clips.map { ($0.speed.rate * 1000).rounded() / 10 })
        let curves = Set(clips.map(CurveChoice.init))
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
            Picker("Inspector.Speed.Curve", selection: Binding {
                curves.count == 1 ? curves.first ?? .steady : .custom
            } set: { choice in
                switch choice {
                case .steady: editor.setSpeedCurve(nil, ofClips: clipIDs)
                case .preset(let preset): editor.setSpeedCurve(preset, ofClips: clipIDs)
                case .custom: break
                }
            }) {
                Text("Inspector.Speed.Curve.None").tag(CurveChoice.steady)
                ForEach(SpeedCurve.Preset.allCases, id: \.self) { Text($0.title).tag(CurveChoice.preset($0)) }
                if curves.count > 1 || curves == [.custom] {
                    Divider()
                    Text(curves.count > 1 ? "Inspector.Mixed" : "Inspector.Speed.Curve.Custom").tag(CurveChoice.custom)
                }
            }
            Toggle("Inspector.Speed.Reverse", isOn: Binding {
                clips.allSatisfy(\.isReversed)
            } set: { editor.setReversed($0, ofClips: clipIDs) })
            Toggle("Inspector.Speed.Ripple", isOn: $timeline.speedRipples)
            Toggle("Inspector.Speed.PreservesPitch", isOn: Binding {
                clips.allSatisfy(\.preservesPitch)
            } set: { editor.setPreservesPitch($0, ofClips: clipIDs) })
        }
    }
}

/// How a clip's speed changes through it, as the picker offers it.
private enum CurveChoice: Hashable {
    case steady, preset(SpeedCurve.Preset), custom

    init(_ clip: Clip) {
        guard let curve = clip.speedCurve else { self = .steady; return }
        self = curve.preset.map(CurveChoice.preset) ?? .custom
    }
}

private extension SpeedCurve.Preset {
    var title: LocalizedStringKey {
        switch self {
        case .speedUp: "Inspector.Speed.Curve.SpeedUp"
        case .slowDown: "Inspector.Speed.Curve.SlowDown"
        case .slowMiddle: "Inspector.Speed.Curve.SlowMiddle"
        case .fastMiddle: "Inspector.Speed.Curve.FastMiddle"
        }
    }
}
