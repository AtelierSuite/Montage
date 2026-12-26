import CoreMedia
import MontageEngine
import SwiftUI

/// How an inspector control changes one of an effect's parameters: at the
/// playhead, either at once or as a drag goes.
@MainActor
struct ParameterEditing<Value: Interpolatable> {
    /// The parameter as it is.
    var parameter: MontageEngine.Animatable<Value>
    /// The playhead's time in the clip, where values are shown and set.
    var time: CMTime { readTime() }
    /// Whether the playhead is on the clip, for keyframes to be set there.
    var canKeyframe: Bool { readCanKeyframe() }
    /// Puts in a changed parameter; `continuously` while a drag goes on.
    var change: (_ parameter: MontageEngine.Animatable<Value>, _ continuously: Bool) -> Void
    /// Ends a drag, making its changes one undo step.
    var endChange: () -> Void

    // Read from the playhead only when they're needed, rather than when the
    // editing is made: whatever reads the playhead is drawn again on every
    // frame while playing, and a parameter without keyframes looks the same
    // all the way through.
    private let readTime: () -> CMTime
    private let readCanKeyframe: () -> Bool

    init(
        parameter: MontageEngine.Animatable<Value>, time: @autoclosure @escaping () -> CMTime,
        canKeyframe: @autoclosure @escaping () -> Bool,
        change: @escaping (_ parameter: MontageEngine.Animatable<Value>, _ continuously: Bool) -> Void,
        endChange: @escaping () -> Void
    ) {
        self.parameter = parameter
        readTime = time
        readCanKeyframe = canKeyframe
        self.change = change
        self.endChange = endChange
    }

    /// The value at the playhead, which only reads the playhead if the
    /// parameter has keyframes.
    var value: Value { parameter.isAnimated ? parameter.value(at: time) : parameter.value }

    /// Whether the playhead is on one of the parameter's keyframes.
    var isOnKeyframe: Bool { parameter.isAnimated && parameter.hasKeyframe(at: time) }

    /// Sets the value at the playhead: throughout, or as a keyframe there
    /// once the parameter has keyframes.
    func set(_ value: Value, continuously: Bool = false) {
        var parameter = parameter
        parameter.set(value, at: time)
        change(parameter, continuously)
    }
}

/// A parameter's name and value over a slider, with a button to keyframe it
/// at the playhead. Shows one number of the parameter, such as one channel
/// of a colour's.
struct ParameterSlider<Value: Interpolatable>: View {
    private let title: LocalizedStringResource
    private let editing: ParameterEditing<Value>
    private let range: ClosedRange<Double>
    /// For frequencies: equal steps along the slider multiply the value.
    private let isLogarithmic: Bool
    private let format: (Double) -> String
    private let component: (Value) -> Double
    private let setComponent: (inout Value, Double) -> Void

    /// Whether the slider's being dragged, so each move isn't an undo step.
    @State private var isDragging = false

    init(
        _ title: LocalizedStringResource, _ editing: ParameterEditing<Value>, in range: ClosedRange<Double>,
        isLogarithmic: Bool = false, format: @escaping (Double) -> String = ParameterFormat.decimal,
        component: @escaping (Value) -> Double, setComponent: @escaping (inout Value, Double) -> Void
    ) {
        self.title = title
        self.editing = editing
        self.range = range
        self.isLogarithmic = isLogarithmic
        self.format = format
        self.component = component
        self.setComponent = setComponent
    }

    var body: some View {
        let value = component(editing.value)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                KeyframeButton(title: title, editing: editing)
            }
            Slider(value: Binding {
                position(of: min(max(value, range.lowerBound), range.upperBound))
            } set: { position in
                var whole = editing.value
                setComponent(&whole, isLogarithmic ? pow(10, position) : position)
                editing.set(whole, continuously: isDragging)
            }, in: position(of: range.lowerBound)...position(of: range.upperBound)) { dragging in
                isDragging = dragging
                if !dragging { editing.endChange() }
            }
            .labelsHidden()
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: format(value)))
            // Taken away mid-drag, as when the selection changes, the drag
            // still ends.
            .onDisappear { if isDragging { editing.endChange() } }
        }
    }

    private func position(of value: Double) -> Double {
        isLogarithmic ? log10(value) : value
    }
}

extension ParameterSlider where Value == Double {
    init(
        _ title: LocalizedStringResource, _ editing: ParameterEditing<Double>, in range: ClosedRange<Double>,
        isLogarithmic: Bool = false, format: @escaping (Double) -> String = ParameterFormat.decimal
    ) {
        self.init(title, editing, in: range, isLogarithmic: isLogarithmic, format: format, component: { $0 }, setComponent: { $0 = $1 })
    }
}

/// How parameters' values read beside their sliders.
enum ParameterFormat {
    static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }

    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    static func whole(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    static func degrees(_ value: Double) -> String {
        Measurement(value: value, unit: UnitAngle.degrees)
            .formatted(.measurement(width: .narrow, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func kelvin(_ value: Double) -> String {
        Measurement(value: value, unit: UnitTemperature.kelvin)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func stops(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false)))
    }
}

/// A diamond that sets a keyframe at the playhead, or takes away the one
/// there: filled on a keyframe, outlined when the parameter has keyframes
/// elsewhere.
struct KeyframeButton<Value: Interpolatable>: View {
    let title: LocalizedStringResource
    let editing: ParameterEditing<Value>

    var body: some View {
        let isOnKeyframe = editing.isOnKeyframe
        Button {
            var parameter = editing.parameter
            parameter.toggleKeyframe(at: editing.time)
            editing.change(parameter, false)
        } label: {
            Label(isOnKeyframe ? "Inspector.Keyframe.Remove" : "Inspector.Keyframe.Add",
                  systemImage: isOnKeyframe ? "diamond.fill" : "diamond")
                .labelStyle(.iconOnly)
                .foregroundStyle(editing.parameter.isAnimated ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
        }
        .buttonStyle(.borderless)
        .disabled(!editing.canKeyframe)
        .help(Text(isOnKeyframe ? "Inspector.Keyframe.Remove" : "Inspector.Keyframe.Add"))
        .accessibilityLabel(KeyframeLabel.accessibilityLabel(for: title, isOnKeyframe: isOnKeyframe))
        .contextMenu {
            // On a keyframe, how this parameter travels on from it.
            if editing.parameter.isAnimated, let interpolation = editing.parameter.interpolation(at: editing.time) {
                EasingPicker(interpolation: interpolation, showsCurve: false) { interpolation, _ in
                    var parameter = editing.parameter
                    parameter.setInterpolation(interpolation, at: editing.time)
                    editing.change(parameter, false)
                }
            }
        }
    }
}

enum KeyframeLabel {
    /// What VoiceOver reads for a keyframe diamond, naming its parameter.
    static func accessibilityLabel(for title: LocalizedStringResource, isOnKeyframe: Bool) -> String {
        let format = isOnKeyframe
            ? String(localized: "Inspector.Keyframe.Remove.Named") : String(localized: "Inspector.Keyframe.Add.Named")
        return String(format: format, String(localized: title))
    }
}
