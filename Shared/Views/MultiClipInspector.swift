import MontageEngine
import SwiftUI

/// The inspector for several clips: what they share, shown as mixed where
/// they differ, each change made to all of them as one undo step.
struct MultiClipInspector: View {
    @Environment(ProjectEditor.self) private var editor
    let clips: [(track: Track, clip: Clip)]

    var body: some View {
        let ids = clips.map(\.clip.id)
        let visual = clips.filter { $0.track.kind == .video }.map(\.clip)
        let sounding = clips.filter { AudioEffectsSection.hasSound($0.clip, on: $0.track, in: editor.project) }.map(\.clip)
        let retimable = ids.filter { editor.project.canChangeSpeed(of: $0) }
        Form {
            Section {
                Text(String(format: String(localized: "Inspector.Multiple.Title"), clips.count))
                    .font(.headline)
            }
            if !retimable.isEmpty {
                SpeedControls(clipIDs: retimable)
            }
            if !visual.isEmpty {
                Section("Inspector.Layer") {
                    slider("Inspector.Layer.Opacity", clips: visual, value: \.opacity.value, key: "Opacity") {
                        $0.opacity = MontageEngine.Animatable($1)
                    }
                    Picker("Inspector.Layer.BlendMode", selection: Binding {
                        Set(visual.map(\.blendMode)).count == 1 ? visual.first?.blendMode : nil
                    } set: { mode in
                        guard let mode else { return }
                        editor.changeClips(visual.map(\.id), String(localized: "Inspector.Action.ChangeLayer")) { $0.blendMode = mode }
                    }) {
                        if Set(visual.map(\.blendMode)).count > 1 {
                            Text("Inspector.Mixed").tag(MontageEngine.BlendMode?.none)
                        }
                        ForEach(MontageEngine.BlendMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(Optional(mode))
                        }
                    }
                }
                effectsSection(clips: visual, isVideo: true)
            }
            if !sounding.isEmpty {
                Section("Inspector.Audio") {
                    slider("Inspector.Audio.Volume", clips: sounding, value: \.volume.value, key: "Volume") {
                        $0.volume = MontageEngine.Animatable($1)
                    }
                    AudioFadeControls(clipIDs: sounding.map(\.id))
                }
                effectsSection(clips: sounding, isVideo: false)
            }
        }
        .formStyle(.grouped)
    }

    /// A percentage slider over a value of each clip, which sets it, without
    /// keyframes, on all of them.
    private func slider(
        _ title: LocalizedStringKey, clips: [Clip], value: KeyPath<Clip, Double>, key: String,
        set: @escaping (inout Clip, Double) -> Void
    ) -> some View {
        let values = clips.map { $0[keyPath: value] }
        let isMixed = Set(values.map { ($0 * 100).rounded() }).count > 1
        let ids = clips.map(\.id)
        let actionName = String(localized: key == "Volume" ? "Inspector.Action.ChangeVolume" : "Inspector.Action.ChangeLayer")
        return LabeledContent {
            HStack {
                Slider(value: Binding {
                    values.first ?? 1
                } set: { newValue in
                    editor.changeClips(ids, actionName, coalescing: "Multiple.\(key)") { set(&$0, newValue) }
                }, in: 0...1)
                Text(verbatim: isMixed ? String(localized: "Inspector.Mixed") : ParameterFormat.percent(values.first ?? 1))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }

    /// The effects on any of the clips, by kind, with how many clips have
    /// each, a button to take them off all of them, and a menu to add one to
    /// all of them.
    private func effectsSection(clips: [Clip], isVideo: Bool) -> some View {
        let ids = clips.map(\.id)
        let kinds = (isVideo ? MultiClipEffect.video : MultiClipEffect.audio)
        let present = kinds.filter { kind in clips.contains { $0.effects.contains { kind.matches($0.kind) } } }
        return Section {
            ForEach(present) { kind in
                let count = clips.filter { $0.effects.contains { kind.matches($0.kind) } }.count
                HStack {
                    Text(kind.title)
                    Spacer()
                    Text(String(format: String(localized: "Inspector.Multiple.EffectCount"), count, clips.count))
                        .foregroundStyle(.secondary)
                    Button("Inspector.Effect.Remove", systemImage: "minus.circle") {
                        editor.removeEffects(fromClips: ids) { kind.matches($0.kind) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            Menu {
                ForEach(kinds) { kind in
                    Button(kind.title) { editor.addEffect(kind.make(), toClips: ids) }
                }
            } label: {
                Label("Inspector.AddEffect", systemImage: "plus")
            }
        } header: {
            Text(isVideo ? "Inspector.Multiple.VideoEffects" : "Inspector.Multiple.AudioEffects")
        }
    }
}

/// A kind of effect, as the inspector for several clips adds and removes it.
private enum MultiClipEffect: String, Identifiable, CaseIterable {
    case colorCorrection, mosaic, gain, pan, equalizer, delay, reverb

    static let video: [Self] = [.colorCorrection, .mosaic]
    static let audio: [Self] = [.gain, .pan, .equalizer, .delay, .reverb]

    var id: Self { self }

    func make() -> Effect.Kind {
        switch self {
        case .colorCorrection: .colorCorrection(ColorCorrection())
        case .mosaic: .mosaic(Mosaic())
        case .gain: .gain(Gain())
        case .pan: .pan(Pan())
        case .equalizer: .equalizer(Equalizer())
        case .delay: .delay(Delay())
        case .reverb: .reverb(Reverb())
        }
    }

    func matches(_ kind: Effect.Kind) -> Bool {
        switch (self, kind) {
        case (.colorCorrection, .colorCorrection), (.mosaic, .mosaic), (.gain, .gain), (.pan, .pan),
             (.equalizer, .equalizer), (.delay, .delay), (.reverb, .reverb): true
        default: false
        }
    }

    var title: String {
        let kind = make()
        return kind.isVideo ? kind.title : AudioEffectEditor.name(of: kind)
    }
}
