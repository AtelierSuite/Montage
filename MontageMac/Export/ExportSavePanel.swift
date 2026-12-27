import AppKit
import CoreMedia
import MontageEngine
import SwiftUI

/// File > Export: a save panel with the export options as its accessory.
/// The export renders to a temporary file and is moved to where the user
/// chose once it's done. File > Export to Photos asks for the options alone,
/// and adds the export to the photo library.
@MainActor
enum ExportSavePanel {
    /// The options last used, as the next export's starting point.
    private static var lastSettings = ExportSettings()

    static func begin(for window: NSWindow, document: ProjectDocument, title: String) {
        let editor = document.editor
        let model = Model(settings: lastSettings.starting(for: editor.project.settings))
        let formats = ExportFormat.allCases.filter { ExportCenter.queue.exporter.supports($0) }
        if !formats.contains(model.settings.format) { model.settings.format = .mp4 }

        let panel = NSSavePanel()
        panel.title = String(localized: "Export.Title")
        panel.prompt = String(localized: "Export.Action")
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [model.settings.format.contentType]
        panel.nameFieldStringValue = "\(title).\(model.settings.format.fileExtension)"

        let accessory = NSHostingView(rootView: Accessory(
            model: model, formats: formats, projectSettings: editor.project.settings, duration: editor.project.duration,
            hasCaptions: !editor.project.captions.isEmpty, markedRange: editor.markedRange
        ) { [weak panel] format in
            guard let panel else { return }
            panel.allowedContentTypes = [format.contentType]
            let name = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = "\(name).\(format.fileExtension)"
        })
        accessory.frame.size = accessory.fittingSize
        panel.accessoryView = accessory

        let markedRange = editor.markedRange
        panel.beginSheetModal(for: window) { [document] response in
            guard response == .OK, let destination = panel.url else { return }
            MainActor.assumeIsolated {
                let name = destination.deletingPathExtension().lastPathComponent
                start(model, title: name, markedRange: markedRange, document: document, access: document.folderAccess, window: window,
                      delivery: .deliver { file in try await moveFile(at: file, to: destination) })
            }
        }
    }

    /// Asks for the options in a sheet, then for access to the photo
    /// library, while the user is here to answer.
    static func beginForPhotos(for window: NSWindow, document: ProjectDocument, title: String) {
        guard window.attachedSheet == nil else { return }
        let editor = document.editor
        let model = Model(settings: lastSettings.starting(for: editor.project.settings))
        let formats = ExportFormat.allCases.filter { $0.canSaveToPhotos && ExportCenter.queue.exporter.supports($0) }
        if !formats.contains(model.settings.format) { model.settings.format = .mp4 }
        let markedRange = editor.markedRange
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.contentViewController = NSHostingController(rootView: PhotosSheet(options: Accessory(
            model: model, formats: formats, projectSettings: editor.project.settings, duration: editor.project.duration,
            hasCaptions: !editor.project.captions.isEmpty,
            markedRange: markedRange
        ) { _ in }) { [weak window, weak sheet] isExporting in
            guard let window, let sheet else { return }
            window.endSheet(sheet)
            #if !(DEBUG && ATELIER_SCREENSHOTS)
            guard isExporting else { return }
            // The project may close while the user is asked.
            let access = document.folderAccess
            Task {
                guard await PhotoLibrary.requestAccess() else {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Export.Photos.NotAllowed")
                    alert.informativeText = String(localized: "Mac.Export.Photos.NotAllowed.Message")
                    _ = await alert.beginSheetModal(for: window)
                    return
                }
                start(model, title: title, markedRange: markedRange, document: document, access: access, window: window,
                      delivery: .deliver { try await PhotoLibrary.saveVideo(at: $0) })
            }
            #endif
        })
        window.beginSheet(sheet)
    }

    private static func start(
        _ model: Model, title: String, markedRange: CMTimeRange?, document: ProjectDocument, access: MCPFolders.Access?,
        window: NSWindow, delivery: ExportJob.Delivery
    ) {
        let editor = document.editor
        let hold = ExportHolds.shared.begin(document, access: access)
        let range = model.rangeOnly ? markedRange : nil
        let makeSource = editor.makeRenderSource(range: range)
        lastSettings = model.settings
        let settings = model.settings
        Task {
            // Asked before it starts, so nothing's silently missing.
            if let omission = await editor.exportOmissionMessage(range: range),
               await !confirmLeavingOut(omission, in: window) { return ExportHolds.shared.end(hold) }
            let job = ExportCenter.queue.enqueue(title: title, settings: settings, delivery: delivery, makeSource: makeSource)
            ExportHolds.shared.tie(hold, to: job)
            ExportsWindowController.shared.showWindow(nil)
        }
    }

    private static func confirmLeavingOut(_ message: String, in window: NSWindow) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Export.LeftOut.Title")
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Export.LeftOut.Continue"))
        alert.addButton(withTitle: String(localized: "Export.Cancel"))
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    /// Off the main actor: to another volume, a move copies the whole movie.
    @concurrent
    nonisolated static func moveFile(at file: URL, to destination: URL) async throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: file)
        } else {
            try manager.moveItem(at: file, to: destination)
        }
    }

    @MainActor
    @Observable
    final class Model {
        var settings: ExportSettings
        var rangeOnly = false

        init(settings: ExportSettings) {
            self.settings = settings
        }
    }

    private struct PhotosSheet: View {
        let options: Accessory
        /// Called with whether to export.
        let done: (Bool) -> Void

        var body: some View {
            VStack(spacing: 0) {
                options
                HStack {
                    Spacer()
                    Button("Export.Cancel", role: .cancel) { done(false) }
                        .keyboardShortcut(.cancelAction)
                    Button("Export.Action") { done(true) }
                        .keyboardShortcut(.defaultAction)
                }
                .padding([.horizontal, .bottom], 20)
            }
        }
    }

    private struct Accessory: View {
        @Bindable var model: Model
        let formats: [ExportFormat]
        let projectSettings: ProjectSettings
        let duration: CMTime
        let hasCaptions: Bool
        let markedRange: CMTimeRange?
        let formatChanged: (ExportFormat) -> Void

        var body: some View {
            Form {
                ExportOptionsForm(
                    settings: $model.settings, formats: formats, projectSettings: projectSettings, duration: duration, hasCaptions: hasCaptions,
                    markedRange: markedRange, rangeOnly: $model.rangeOnly
                )
            }
            .formStyle(.columns)
            .fixedSize()
            .padding(20)
            .onChange(of: model.settings.format) { _, format in formatChanged(format) }
        }
    }
}
