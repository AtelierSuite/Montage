import MontageEngine
import SwiftUI

/// How the timeline edits, in a menu beside the edit tools: snapping, how
/// trimming treats the clips after, selecting several clips by tapping,
/// whether preview plays proxies and shows safe-area guides, and zoom, with the edits that have no
/// button of their own.
struct TimelineOptionsMenu<Label: View>: View {
    @Environment(ProjectEditor.self) private var editor
    @ViewBuilder let label: Label

    var body: some View {
        @Bindable var editor = editor
        @Bindable var timeline = editor.timeline
        @Bindable var previewSettings = PreviewSettings.shared
        Menu {
            Section {
                Toggle("Timeline.Snapping", systemImage: "arrow.right.and.line.vertical.and.arrow.left", isOn: $timeline.isSnapping)
                Toggle("Timeline.SelectMultiple", systemImage: "checkmark.circle", isOn: $timeline.selectsMultiple)
            }
            Picker("Timeline.TrimStyle", selection: $timeline.trimStyle) {
                Text("Timeline.TrimStyle.Trim").tag(TrimStyle.trim)
                Text("Timeline.TrimStyle.Ripple").tag(TrimStyle.ripple)
                Text("Timeline.TrimStyle.Roll").tag(TrimStyle.roll)
            }
            .pickerStyle(.menu)
            Toggle("Timeline.SyncTracks", systemImage: "rectangle.stack", isOn: $timeline.syncsTracks)
            Section {
                Button("Edit.RippleDelete", systemImage: "delete.backward") { editor.deleteSelection(ripple: true) }
                    .disabled(!editor.canDelete)
                Button("Edit.AddMarker", systemImage: "bookmark") { editor.addMarkerAtPlayhead() }
                    .disabled(!editor.playback.hasContent)
                Button("Edit.AddFreezeFrame", systemImage: "snowflake") { editor.addFreezeFrame() }
                    .disabled(!editor.canAddFreezeFrame)
                Button("Edit.AddCrossDissolve", systemImage: "square.split.diagonal") { editor.addCrossDissolve() }
                    .disabled(!editor.canAddTransition)
                Button("Edit.SelectAll", systemImage: "checklist") { editor.selectAllClips() }
                Menu("Timeline.Captions", systemImage: "captions.bubble") { CaptionMenuItems() }
            }
            Section {
                Button("Edit.Paste", systemImage: "doc.on.clipboard") { editor.paste() }
                    .disabled(!editor.canPaste)
                Menu("Edit.PasteAttributes", systemImage: "paintbrush") {
                    ForEach(ClipAttributes.choices, id: \.title) { choice in
                        Button(choice.title) { editor.pasteAttributes(choice.attributes) }
                    }
                }
                .disabled(!editor.canPasteAttributes)
            }
            if editor.markedRange != nil {
                Section("Timeline.MarkedRange") {
                    Button("Transport.PlayRange", systemImage: "play") { editor.playMarkedRange(loops: false) }
                    Button("Transport.LoopRange", systemImage: "repeat") { editor.playMarkedRange(loops: true) }
                    Button("Edit.DeleteRange", systemImage: "scissors") { editor.deleteMarkedRange(ripple: false) }
                    Button("Edit.RippleDeleteRange", systemImage: "delete.backward") { editor.deleteMarkedRange(ripple: true) }
                    Button("Transport.ClearRange", systemImage: "xmark") { editor.clearMarkedRange() }
                }
            }
            Section {
                Button("Marker.Previous", systemImage: "chevron.left") { editor.goToPreviousMarker() }
                    .disabled(editor.previousMarker == nil)
                Button("Marker.Next", systemImage: "chevron.right") { editor.goToNextMarker() }
                    .disabled(editor.nextMarker == nil)
                if !editor.project.markers.isEmpty {
                    Menu("Inspector.Markers", systemImage: "bookmark") {
                        ForEach(editor.project.markers) { marker in
                            Button {
                                editor.goToMarker(marker)
                            } label: {
                                Text(verbatim: "\(editor.playback.frames.timecode(marker.time))  \(marker.name)")
                            }
                        }
                    }
                }
            }
            Section {
                Button("Inspector.Keyframes.Previous", systemImage: "chevron.left.2") { editor.goToPreviousKeyframe() }
                    .disabled(editor.previousKeyframeTime == nil)
                Button("Inspector.Keyframes.Next", systemImage: "chevron.right.2") { editor.goToNextKeyframe() }
                    .disabled(editor.nextKeyframeTime == nil)
            }
            Section {
                Toggle("Preview.UseProxies", systemImage: "rectangle.compress.vertical", isOn: $editor.usesProxies)
                Toggle("Preview.SafeAreaGuides", systemImage: "squareshape.dotted.squareshape", isOn: $previewSettings.showsSafeAreaGuides)
            }
            Section {
                Button("Timeline.ZoomIn", systemImage: "plus.magnifyingglass") { timeline.zoom(by: 1.5) }
                Button("Timeline.ZoomOut", systemImage: "minus.magnifyingglass") { timeline.zoom(by: 1 / 1.5) }
            }
        } label: {
            label
        }
    }
}
