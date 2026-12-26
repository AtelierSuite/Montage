import CoreMedia
import MontageEngine
import SwiftUI

/// A clip's sound in the inspector: how loud it's playing, and its audio
/// effects in the order they run, each with its settings, a switch to turn it
/// off and a button to remove it.
///
/// Settings are shown, and changed, at the playhead: a keyframed one gets a
/// keyframe there.
struct AudioEffectsSection: View {
    @Environment(ProjectEditor.self) private var editor
    let clipID: Clip.ID

    var body: some View {
        if let (track, clip) = editor.project.clip(id: clipID), Self.hasSound(clip, on: track, in: editor.project) {
            Section {
                AudioLevelMeter(clipID: clipID)
                VolumeSlider(clip: clip)
                AudioFadeControls(clipIDs: [clip.id])
                addMenu
            } header: {
                Text("Inspector.Audio")
            }
            ForEach(clip.effects.filter { !$0.kind.isVideo }) { effect in
                let editing = EffectEditing(editor: editor, clip: clip, effect: effect)
                Section {
                    AudioEffectEditor(editing: editing)
                        .disabled(!effect.isEnabled)
                } header: {
                    header(for: editing)
                }
            }
        }
    }

    /// Whether the clip plays any sound: an audio clip, or a video clip whose
    /// sound hasn't been split off, of media that has some.
    static func hasSound(_ clip: Clip, on track: Track, in project: Project) -> Bool {
        guard track.kind == .audio || !clip.isAudioDetached else { return false }
        guard let item = project.mediaItem(id: clip.mediaID) else { return false }
        return item.kind != .image && (item.metadata.hasAudio || item.metadata.duration == .zero)
    }

    private var addMenu: some View {
        Menu("Inspector.Audio.AddEffect") {
            Button("AudioEffect.Gain") { editor.addEffect(.gain(Gain()), toClip: clipID) }
            Button("AudioEffect.Pan") { editor.addEffect(.pan(Pan()), toClip: clipID) }
            Button("AudioEffect.Equalizer") { editor.addEffect(.equalizer(Equalizer()), toClip: clipID) }
            Button("AudioEffect.Delay") { editor.addEffect(.delay(Delay()), toClip: clipID) }
            Button("AudioEffect.Reverb") { editor.addEffect(.reverb(Reverb()), toClip: clipID) }
        }
    }

    private func header(for editing: EffectEditing) -> some View {
        let effect = editing.effect
        return HStack {
            Text(AudioEffectEditor.name(of: effect.kind))
            Spacer()
            Toggle("Inspector.Effect.Enabled", isOn: editing.binding(\.isEnabled))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                // Turned on, it would do nothing.
                .disabled(effect.kind.isUnsupported)
            Button("Inspector.Effect.Remove", systemImage: "minus.circle") {
                editor.removeEffect(effect.id, fromClip: clipID)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }
}

/// One audio effect's settings.
struct AudioEffectEditor: View {
    let editing: EffectEditing

    static func name(of kind: Effect.Kind) -> String {
        switch kind {
        case .gain: String(localized: "AudioEffect.Gain")
        case .pan: String(localized: "AudioEffect.Pan")
        case .equalizer: String(localized: "AudioEffect.Equalizer")
        case .delay: String(localized: "AudioEffect.Delay")
        case .reverb: String(localized: "AudioEffect.Reverb")
        case .colorCorrection, .mosaic: ""
        case .unsupported(let effect): String(format: String(localized: "Effect.Unsupported"), effect.name)
        }
    }

    private static let rooms: [Reverb.Room] = [.smallRoom, .mediumRoom, .largeHall, .cathedral, .plate]

    var body: some View {
        switch editing.effect.kind {
        case .gain:
            ParameterSlider("AudioEffect.Gain.Level", editing.parameter(\.gain.decibels), in: -24...24, format: Self.decibels)
        case .pan:
            ParameterSlider("AudioEffect.Pan.Position", editing.parameter(\.pan.position), in: -1...1, format: Self.pan)
        case .equalizer(let equalizer):
            ForEach(equalizer.bands.indices, id: \.self) { index in
                VStack(alignment: .leading) {
                    Text(verbatim: String(format: String(localized: "AudioEffect.Equalizer.Band"), (index + 1).formatted()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ParameterSlider("AudioEffect.Equalizer.Frequency", editing.parameter(\.equalizer.bands[index].frequency),
                                    in: 20...20_000, isLogarithmic: true, format: Self.hertz)
                    ParameterSlider("AudioEffect.Equalizer.Gain", editing.parameter(\.equalizer.bands[index].gain),
                                    in: -24...24, format: Self.decibels)
                    ParameterSlider("AudioEffect.Equalizer.Bandwidth", editing.parameter(\.equalizer.bands[index].bandwidth),
                                    in: 0.05...5, format: Self.octaves)
                }
            }
        case .delay:
            ParameterSlider("AudioEffect.Delay.Time", editing.parameter(\.delay.time), in: 0.01...2, format: Self.seconds)
            ParameterSlider("AudioEffect.Delay.Feedback", editing.parameter(\.delay.feedback), in: 0...0.95,
                            format: ParameterFormat.percent)
            ParameterSlider("AudioEffect.Mix", editing.parameter(\.delay.mix), in: 0...1, format: ParameterFormat.percent)
        case .reverb:
            Picker("AudioEffect.Reverb.Room", selection: editing.binding(\.reverb.room)) {
                ForEach(Self.rooms, id: \.self) { room in
                    Text(Self.name(of: room)).tag(room)
                }
            }
            ParameterSlider("AudioEffect.Mix", editing.parameter(\.reverb.mix), in: 0...1, format: ParameterFormat.percent)
        case .colorCorrection, .mosaic:
            EmptyView()
        case .unsupported:
            Text("Inspector.Effect.Unsupported")
                .foregroundStyle(.secondary)
        }
    }

    private static func name(of room: Reverb.Room) -> LocalizedStringKey {
        switch room {
        case .smallRoom: "AudioEffect.Reverb.Room.SmallRoom"
        case .mediumRoom: "AudioEffect.Reverb.Room.MediumRoom"
        case .largeHall: "AudioEffect.Reverb.Room.LargeHall"
        case .cathedral: "AudioEffect.Reverb.Room.Cathedral"
        case .plate: "AudioEffect.Reverb.Room.Plate"
        }
    }

    // MARK: - Formatting

    private static func decibels(_ value: Double) -> String {
        String(format: String(localized: "AudioEffect.Decibels"), value.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))))
    }

    private static func pan(_ value: Double) -> String {
        if abs(value) < 0.005 { return String(localized: "AudioEffect.Pan.Centre") }
        let amount = Int((abs(value) * 100).rounded())
        return String(format: String(localized: value < 0 ? "AudioEffect.Pan.Left" : "AudioEffect.Pan.Right"), amount.formatted())
    }

    private static func hertz(_ value: Double) -> String {
        Measurement(value: value, unit: UnitFrequency.hertz)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    private static func octaves(_ value: Double) -> String {
        String(format: String(localized: "AudioEffect.Equalizer.Octaves"), value.formatted(.number.precision(.fractionLength(2))))
    }

    private static func seconds(_ value: Double) -> String {
        Measurement(value: value * 1000, unit: UnitDuration.milliseconds)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }
}

/// Each kind of audio effect's parameters, reached by key path.
private extension Effect {
    var gain: Gain {
        get {
            if case .gain(let gain) = kind { return gain }
            return Gain()
        }
        set { kind = .gain(newValue) }
    }

    var pan: Pan {
        get {
            if case .pan(let pan) = kind { return pan }
            return Pan()
        }
        set { kind = .pan(newValue) }
    }

    var equalizer: Equalizer {
        get {
            if case .equalizer(let equalizer) = kind { return equalizer }
            return Equalizer()
        }
        set { kind = .equalizer(newValue) }
    }

    var delay: Delay {
        get {
            if case .delay(let delay) = kind { return delay }
            return Delay()
        }
        set { kind = .delay(newValue) }
    }

    var reverb: Reverb {
        get {
            if case .reverb(let reverb) = kind { return reverb }
            return Reverb()
        }
        set { kind = .reverb(newValue) }
    }
}

/// The clip's volume at the playhead, keyframeable like any parameter. A
/// view of its own, as it follows the playhead.
private struct VolumeSlider: View {
    @Environment(ProjectEditor.self) private var editor
    let clip: Clip

    var body: some View {
        let editor = editor
        let clipID = clip.id
        ParameterSlider("Inspector.Audio.Volume", ParameterEditing(
            parameter: clip.volume, time: editor.clipTime(in: clip), canKeyframe: editor.isPlayheadOn(clip),
            change: { volume, continuously in
                editor.changeClip(clipID, String(localized: "Inspector.Action.ChangeVolume"), continuously: continuously) {
                    $0.volume = volume
                }
            },
            endChange: { editor.endGesture() }
        ), in: 0...1, format: ParameterFormat.percent)
    }
}
