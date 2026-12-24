import AppKit
import MontageEngine
import MontageFormats
import SwiftUI
import UniformTypeIdentifiers

/// File > Import Project and File > Export Timeline: projects to and from
/// other editors.
extension ProjectWindowController {
    // MARK: - Importing

    /// Chooses another editor's project to put in place of this one.
    @objc func importProject(_ sender: Any?) {
        guard let window, !projectImport.isImporting else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ProjectImport.importableTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "ProjectImport.Action")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.confirmReplacing { self?.beginImport(from: url) } }
        }
    }

    /// Asks before an import replaces a project with something in it.
    private func confirmReplacing(_ proceed: @escaping () -> Void) {
        guard editor.hasContent, let window else {
            proceed()
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "ProjectImport.Replace.Title")
        alert.informativeText = String(localized: "ProjectImport.Replace.Message")
        alert.addButton(withTitle: String(localized: "ProjectImport.Action"))
        alert.addButton(withTitle: String(localized: "ProjectImport.Cancel"))
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { proceed() }
        }
    }

    private func beginImport(from url: URL) {
        let progress = NSHostingController(rootView: ProjectImportProgressView())
        projectImport.onFinish = { [weak self, weak progress] in
            if let progress { progress.presentingViewController?.dismiss(progress) }
            self?.showImportOutcome()
        }
        projectImport.requestFolderAccess = { [weak self, weak progress] folder in
            await [self?.requestAccess(to: folder, over: progress?.view.window)].compactMap { $0 }
        }
        contentViewController?.presentAsSheet(progress)
        projectImport.start(url)
    }

    /// Asks for access to the folder the imported project's media could be
    /// in, with the folder already open, so allowing it is one click.
    private func requestAccess(to folder: URL, over sheet: NSWindow?) async -> URL? {
        guard let parent = sheet ?? window else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.message = String(format: String(localized: "ProjectImport.FolderAccess.Message"), folder.lastPathComponent)
        panel.prompt = String(localized: "ProjectImport.FolderAccess.Allow")
        return await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: parent) { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
    }

    /// The report of what came across, or why nothing did.
    private func showImportOutcome() {
        if let failure = projectImport.failure, let window {
            projectImport.failure = nil
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "ProjectImport.Failed.Title")
            alert.informativeText = failure
            alert.beginSheetModal(for: window)
        } else if let report = projectImport.report {
            projectImport.report = nil
            show(InterchangeReport(report.contents, timelineName: report.timelineName, documentName: documentTitle))
        }
    }

    private func show(_ report: InterchangeReport) {
        var sheet: NSViewController?
        let view = InterchangeReportView(
            report: report, frames: FrameTime(frameDuration: editor.project.settings.frameDuration)
        ) { if let sheet { sheet.presentingViewController?.dismiss(sheet) } }
        let controller = NSHostingController(rootView: view)
        // A sheet's window takes its title from the controller, not
        // the view's navigation title, and is "Untitled" without one.
        controller.title = report.title
        sheet = controller
        contentViewController?.presentAsSheet(controller)
    }

    // MARK: - Exporting

    /// Asks where to save the timeline in the format the menu item names,
    /// writes it, and says what it had to leave out.
    @objc func exportTimeline(_ sender: Any?) {
        guard let window, editor.canExport, let tag = (sender as? NSMenuItem)?.tag,
              TimelineFormat.allCases.indices.contains(tag) else { return }
        let format = TimelineFormat.allCases[tag]
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = "\(documentTitle).\(format.fileExtension)"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.write(format, to: destination) }
            }
        }
    }

    private func write(_ format: TimelineFormat, to destination: URL) async {
        let progress = NSHostingController(rootView: ProjectImportProgressView(title: "Export.Status.Rendering"))
        contentViewController?.presentAsSheet(progress)
        let result: Result<ExportReport, Error>
        do {
            let name = destination.deletingPathExtension().lastPathComponent
            let file = try ProjectEditor.temporaryTimelineFile(named: name, format: format)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let report = try await editor.writeTimeline(as: format, named: name, to: file)
            try await ExportSavePanel.moveFile(at: file, to: destination)
            result = .success(report)
        } catch {
            result = .failure(error)
        }
        progress.presentingViewController?.dismiss(progress)
        switch result {
        case .success(let report):
            if !report.isEmpty { show(InterchangeReport(report, documentName: documentTitle)) }
        case .failure(let error):
            if let window { _ = await NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
}
