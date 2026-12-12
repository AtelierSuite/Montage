import CoreMedia
import MontageEngine
import SwiftUI

extension MarkerColor {
    var color: Color {
        switch self {
        case .orange: .orange
        case .red: .red
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .orange: "Marker.Color.Orange"
        case .red: "Marker.Color.Red"
        case .yellow: "Marker.Color.Yellow"
        case .green: "Marker.Color.Green"
        case .blue: "Marker.Color.Blue"
        case .purple: "Marker.Color.Purple"
        }
    }
}

/// The selected marker's name, colour and time, and every marker in the
/// project to go to.
struct MarkerInspector: View {
    @Environment(ProjectEditor.self) private var editor
    let marker: Marker

    var body: some View {
        Form {
            Section("Inspector.Marker.Title") {
                TextField("Inspector.Marker.Name", text: Binding {
                    marker.name
                } set: { editor.renameMarker(marker.id, to: $0) })
                Picker("Inspector.Marker.Color", selection: Binding {
                    marker.color
                } set: { editor.setMarkerColor(marker.id, $0) }) {
                    ForEach(MarkerColor.allCases, id: \.self) { color in
                        Label { Text(color.title) } icon: {
                            Image(systemName: "circle.fill").foregroundStyle(color.color)
                        }
                        .tag(color)
                    }
                }
                LabeledContent("Inspector.Marker.Time") {
                    Text(verbatim: editor.playback.frames.timecode(marker.time))
                        .monospacedDigit()
                }
                Button("Inspector.Marker.Remove", systemImage: "trash", role: .destructive) {
                    editor.removeMarkers([marker.id])
                }
            }
            MarkerList()
        }
        .formStyle(.grouped)
    }
}

/// Every marker, in time order: tap to go to one.
struct MarkerList: View {
    @Environment(ProjectEditor.self) private var editor

    var body: some View {
        Section("Inspector.Markers") {
            ForEach(editor.project.markers) { marker in
                Button {
                    editor.goToMarker(marker)
                } label: {
                    HStack {
                        Image(systemName: "bookmark.fill")
                            .foregroundStyle(marker.color.color)
                        Text(verbatim: marker.name.isEmpty ? String(localized: "Inspector.Marker.Untitled") : marker.name)
                            .foregroundStyle(marker.name.isEmpty ? .secondary : .primary)
                        Spacer()
                        Text(verbatim: editor.playback.frames.timecode(marker.time))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(marker.id == editor.timeline.selectedMarkerID ? Color.accentColor.opacity(0.15) : nil)
                .contextMenu {
                    Button("Inspector.Marker.Remove", systemImage: "trash", role: .destructive) {
                        editor.removeMarkers([marker.id])
                    }
                }
            }
        }
    }
}
