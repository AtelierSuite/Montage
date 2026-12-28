import AVFoundation
import MontageFormats
import SwiftUI

#if DEBUG && ATELIER_SCREENSHOTS && targetEnvironment(simulator)
@main
struct MontageApp: App {
    @State private var document: MontageDocument
    private let projectURL: URL

    init() {
        guard Bundle.main.object(forInfoDictionaryKey: "AtelierScreenshotBuild") as? Bool == true,
              let folder = UserDefaults.standard.string(forKey: "ScreenshotFolder"),
              UUID(uuidString: folder) != nil,
              let file = UserDefaults.standard.string(forKey: "ScreenshotOpen"),
              ["Sky Club.montage", "星空研究部.montage"].contains(file) else {
            preconditionFailure("Run capture.sh to stage the sample film")
        }
        let url = URL.cachesDirectory.appending(path: folder).appending(path: file)
        projectURL = url
        do {
            var sample = MontageDocument()
            sample.project = try ProjectPackage.read(FileWrapper(url: url, options: []))
            _document = State(initialValue: sample)
        } catch {
            preconditionFailure("Could not load the sample film: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                ProjectEditorView(document: $document, fileURL: projectURL)
                    .navigationTitle(projectURL.deletingPathExtension().lastPathComponent)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }
}
#else
@main
struct MontageApp: App {
    @State private var launchReveal = DocumentLaunchReveal()

    init() {
        // Previews are heard with the silent switch on, as in other video editors.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        // Exports keep going when the user leaves the app.
        let queue = ExportCenter.queue
        queue.observers.append(BackgroundExports(queue: queue))
    }

    var body: some Scene {
        DocumentGroup(newDocument: MontageDocument()) { configuration in
            ProjectEditorView(document: configuration.$document, fileURL: configuration.fileURL)
        }
        .commands { EditorCommands() }

        DocumentGroupLaunchScene(Text(verbatim: "")) {
            NewDocumentButton("Launch.NewProject", contentType: .montageProject)
        } background: {
            DocumentLaunchBackground(reveal: launchReveal)
        } backgroundAccessoryView: { _ in
            DocumentLaunchRevealTrigger(reveal: launchReveal)
        }
    }
}
#endif
