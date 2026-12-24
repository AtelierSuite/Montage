import CoreMedia
import MontageEngine
import SwiftUI

/// The inspector for a transition: what it is, how long it plays, and a
/// button to take it off.
struct TransitionInspector: View {
    @Environment(ProjectEditor.self) private var editor
    let transition: PlacedTransition

    var body: some View {
        let frames = editor.playback.frames
        let seconds = transition.timelineRange.duration.seconds
        // As long as both clips together, up to ten seconds.
        let longest = max(seconds, min(10, (transition.outgoing.duration + transition.incoming.duration).seconds))
        let frame = frames.frameDuration.seconds
        Form {
            Section {
                if isSoundOnly {
                    Text(ClipTransition.Kind.crossDissolve.title)
                        .font(.headline)
                } else {
                    Picker("Inspector.Transition.Kind", selection: Binding { transition.kind } set: { editor.setSelectedTransitionKind($0) }) {
                        ForEach(ClipTransition.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if transition.kind.hasDirection {
                        Picker("Inspector.Transition.Direction", selection: Binding {
                            transition.direction
                        } set: { editor.setSelectedTransitionDirection($0) }) {
                            ForEach(ClipTransition.Direction.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                }
            }
            Section {
                LabeledContent("Inspector.Transition.Duration") {
                    Text(Duration.seconds(seconds), format: .units(allowed: [.seconds], fractionalPart: .show(length: 2)))
                        .monospacedDigit()
                }
                Slider(value: Binding { seconds } set: { editor.setSelectedTransitionDuration(seconds: $0) },
                       in: frame...max(longest, frame * 2))
                    .accessibilityLabel(Text("Inspector.Transition.Duration"))
                Stepper("Inspector.Transition.OneFrame") {
                    editor.setSelectedTransitionDuration(seconds: seconds + frame)
                } onDecrement: {
                    editor.setSelectedTransitionDuration(seconds: seconds - frame)
                }
            }
            Section {
                Button("Inspector.Transition.Remove", systemImage: "trash", role: .destructive) {
                    editor.removeSelectedTransition()
                }
            }
        }
        .formStyle(.grouped)
    }

    /// On an audio track, a transition only crossfades.
    private var isSoundOnly: Bool {
        editor.project.location(of: transition.outgoing.id).map { editor.project.tracks[$0.trackIndex].kind == .audio } ?? false
    }
}

extension ClipTransition.Kind {
    /// The transition's name, as the timeline and inspector show it.
    var title: String {
        switch self {
        case .crossDissolve: String(localized: "Transition.CrossDissolve")
        case .fadeThroughBlack: String(localized: "Transition.FadeThroughBlack")
        case .fadeThroughWhite: String(localized: "Transition.FadeThroughWhite")
        case .wipe: String(localized: "Transition.Wipe")
        case .push: String(localized: "Transition.Push")
        case .slide: String(localized: "Transition.Slide")
        }
    }
}

extension ClipTransition.Direction {
    var title: String {
        switch self {
        case .left: String(localized: "Transition.Direction.Left")
        case .right: String(localized: "Transition.Direction.Right")
        case .up: String(localized: "Transition.Direction.Up")
        case .down: String(localized: "Transition.Direction.Down")
        }
    }
}
