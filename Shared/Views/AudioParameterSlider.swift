import CoreMedia
import MontageEngine
import SwiftUI

/// A slider for one of an audio effect's `Animatable` parameters, with its value
/// beside it.
///
/// While it's dragged, each step goes to `onPreview`, so it's heard (or seen)
/// at once; the step that ends the drag goes to `onCommit`, which makes the
/// one undo step. A change made without a drag, such as with the arrow keys,
/// is committed straight away.
struct AudioParameterSlider: View {
    enum Scale {
        case linear
        /// For frequencies: equal steps along the slider multiply the value.
        case logarithmic
    }

    let title: LocalizedStringResource
    let value: Double
    let range: ClosedRange<Double>
    var scale = Scale.linear
    let format: (Double) -> String
    let onPreview: (Double) -> Void
    let onCommit: (Double) -> Void
    /// The parameter's keyframe at the playhead, for a diamond to set or
    /// take away; nil leaves the diamond out.
    var keyframe: Keyframing?

    /// Whether there's a keyframe at the playhead, whether there are any,
    /// and what the diamond does.
    struct Keyframing {
        var isOnKeyframe: Bool
        var isAnimated: Bool
        var isEnabled: Bool
        var toggle: () -> Void
    }

    @State private var draft: Double?
    @State private var isEditing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: format(draft ?? value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if let keyframe {
                    Button(action: keyframe.toggle) {
                        Label(keyframe.isOnKeyframe ? "Inspector.Keyframe.Remove" : "Inspector.Keyframe.Add",
                              systemImage: keyframe.isOnKeyframe ? "diamond.fill" : "diamond")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(keyframe.isAnimated ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    }
                    .buttonStyle(.borderless)
                    .disabled(!keyframe.isEnabled)
                    .help(Text(keyframe.isOnKeyframe ? "Inspector.Keyframe.Remove" : "Inspector.Keyframe.Add"))
                    .accessibilityLabel(KeyframeLabel.accessibilityLabel(for: title, isOnKeyframe: keyframe.isOnKeyframe))
                }
            }
            .font(.callout)
            Slider(value: position, in: positionRange) { editing in
                isEditing = editing
                if !editing { commitDraft() }
            }
            .labelsHidden()
            // Taken away mid-drag, the drag still ends.
            .onDisappear { commitDraft() }
        }
    }

    private func commitDraft() {
        guard let draft else { return }
        onCommit(draft)
        self.draft = nil
    }

    /// The slider's own position, which is the value itself unless the
    /// scale is logarithmic.
    private var position: Binding<Double> {
        Binding {
            toPosition(min(max(draft ?? value, range.lowerBound), range.upperBound))
        } set: { position in
            let value = fromPosition(position)
            if isEditing {
                draft = value
                onPreview(value)
            } else {
                onCommit(value)
            }
        }
    }

    private var positionRange: ClosedRange<Double> {
        toPosition(range.lowerBound)...toPosition(range.upperBound)
    }

    private func toPosition(_ value: Double) -> Double {
        scale == .logarithmic ? log10(value) : value
    }

    private func fromPosition(_ position: Double) -> Double {
        scale == .logarithmic ? pow(10, position) : position
    }
}
