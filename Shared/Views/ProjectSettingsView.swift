import CoreMedia
import MontageEngine
import SwiftUI

/// The project's frame size, from presets or typed in, its frame rate and its
/// colours.
struct ProjectSettingsView: View {
    @Environment(ProjectEditor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var width = 1920
    @State private var height = 1080
    @State private var frameDuration = CMTime(value: 1, timescale: 30)
    @State private var colorSpace = ProjectColorSpace.rec709
    /// Called once done, where the sheet isn't dismissed by SwiftUI.
    var onDone: (() -> Void)?

    struct SizePreset: Hashable {
        var title: String
        var width: Int
        var height: Int
    }

    static let sizePresets: [SizePreset] = [
        SizePreset(title: "ProjectSettings.Size.HD", width: 1920, height: 1080),
        SizePreset(title: "ProjectSettings.Size.4K", width: 3840, height: 2160),
        SizePreset(title: "ProjectSettings.Size.720p", width: 1280, height: 720),
        SizePreset(title: "ProjectSettings.Size.Vertical", width: 1080, height: 1920),
        SizePreset(title: "ProjectSettings.Size.Vertical4K", width: 2160, height: 3840),
        SizePreset(title: "ProjectSettings.Size.Square", width: 1080, height: 1080),
        SizePreset(title: "ProjectSettings.Size.Portrait", width: 1080, height: 1350),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("ProjectSettings.Size") {
                    Picker("ProjectSettings.Size.Preset", selection: presetBinding) {
                        ForEach(Self.sizePresets, id: \.self) { preset in
                            Text(LocalizedStringKey(preset.title)).tag(Optional(preset))
                        }
                        Text("ProjectSettings.Size.Custom").tag(SizePreset?.none)
                    }
                    LabeledContent("ProjectSettings.Width") {
                        TextField("ProjectSettings.Width", value: $width, format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                    }
                    LabeledContent("ProjectSettings.Height") {
                        TextField("ProjectSettings.Height", value: $height, format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                    }
                }
                Section {
                    Picker("ProjectSettings.FrameRate", selection: $frameDuration) {
                        ForEach(ProjectSettings.frameRates, id: \.rate) { rate in
                            Text(verbatim: "\(rate.rate.formatted(.number.precision(.fractionLength(0...3)))) fps")
                                .tag(rate.frameDuration)
                        }
                    }
                } footer: {
                    Text("ProjectSettings.Footer")
                }
                Section {
                    Picker("ProjectSettings.ColorSpace", selection: $colorSpace) {
                        ForEach(ProjectColorSpace.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("ProjectSettings.ColorSpace.Footer")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("ProjectSettings.Title")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Relink.Cancel", role: .cancel) { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("ProjectSettings.Apply") {
                        editor.changeSettings(ProjectSettings(
                            renderSize: CGSize(width: width, height: height), frameDuration: frameDuration, colorSpace: colorSpace
                        ))
                        close()
                    }
                    .disabled(!isValid)
                }
            }
        }
        .onAppear {
            let settings = editor.project.settings
            width = Int(settings.renderSize.width)
            height = Int(settings.renderSize.height)
            frameDuration = ProjectSettings.frameRates.first { $0.frameDuration == settings.frameDuration }?.frameDuration
                ?? ProjectSettings.frameDuration(nearestRate: settings.frameRate)
            colorSpace = settings.colorSpace
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 460)
        #endif
    }

    private var isValid: Bool {
        (16...8192).contains(width) && (16...8192).contains(height)
    }

    private var presetBinding: Binding<SizePreset?> {
        Binding {
            Self.sizePresets.first { $0.width == width && $0.height == height }
        } set: { preset in
            guard let preset else { return }
            width = preset.width
            height = preset.height
        }
    }

    private func close() {
        if let onDone { onDone() } else { dismiss() }
    }
}

extension View {
    /// Offers to match the project to the first video put on its timeline.
    func projectSettingsSuggestion(_ editor: ProjectEditor) -> some View {
        modifier(ProjectSettingsSuggestion(editor: editor))
    }
}

private struct ProjectSettingsSuggestion: ViewModifier {
    let editor: ProjectEditor

    func body(content: Content) -> some View {
        let suggested = editor.timeline.suggestedSettings
        content.alert(
            "ProjectSettings.Match.Title",
            isPresented: Binding { suggested != nil } set: { if !$0 { editor.timeline.suggestedSettings = nil } },
            presenting: suggested
        ) { settings in
            Button("ProjectSettings.Match.Change") { editor.changeSettings(settings) }
            Button("ProjectSettings.Match.Keep", role: .cancel) { editor.timeline.suggestedSettings = nil }
        } message: { settings in
            Text(String(format: String(localized: "ProjectSettings.Match.Message"), settings.summary, editor.project.settings.summary))
        }
    }
}
