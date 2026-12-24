import MontageEngine
import SwiftUI

/// Makes captions from what's said on the timeline: picks the language, then
/// shows how far along the listening is.
struct CaptionGenerationView: View {
    @Environment(ProjectEditor.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var languages: [Locale]?
    @State private var language: Locale?
    @State private var progress: SpeechTranscription.Progress?
    @State private var task: Task<Void, Never>?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let languages, !languages.isEmpty {
                        Picker("Captions.Generate.Language", selection: $language) {
                            ForEach(languages, id: \.identifier) { Text(verbatim: Self.name(of: $0)).tag(Optional($0)) }
                        }
                        .disabled(task != nil)
                    } else if languages == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("Captions.Generate.Unavailable").foregroundStyle(.secondary)
                    }
                } footer: {
                    if languages?.isEmpty == false {
                        Text(editor.project.captions.isEmpty ? "Captions.Generate.Footer" : "Captions.Generate.Footer.Replaces")
                    }
                }
                if task != nil {
                    Section {
                        switch progress {
                        case .preparing(let amount): ProgressView("Captions.Generate.Preparing", value: amount)
                        case .listening(let amount): ProgressView("Captions.Generate.Listening", value: amount)
                        case nil: ProgressView("Captions.Generate.Listening", value: 0)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Captions.Generate.Title")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Relink.Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Captions.Generate.Start") { start() }
                        .disabled(language == nil || task != nil)
                }
            }
            .alert("Captions.Generate.Failed", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }, presenting: failure) { _ in
                Button("ProjectImport.Failed.OK") {}
            } message: {
                Text(verbatim: $0)
            }
        }
        .interactiveDismissDisabled(task != nil)
        .task {
            let found = await SpeechTranscription.languages()
            let preferred = await SpeechTranscription.preferredLanguage()
            languages = found.sorted { Self.name(of: $0).localizedStandardCompare(Self.name(of: $1)) == .orderedAscending }
            language = found.first { $0.identifier == preferred?.identifier } ?? languages?.first
        }
        .onDisappear { task?.cancel() }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 260)
        #endif
    }

    private static func name(of locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    private func start() {
        guard let language else { return }
        progress = nil
        task = Task {
            do {
                try await editor.generateCaptions(in: language) { amount in
                    Task { @MainActor in progress = amount }
                }
                dismiss()
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            task = nil
        }
    }
}
