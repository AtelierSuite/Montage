import AppKit
import UniformTypeIdentifiers

final class Application: NSApplication {
    private var isTerminating = false

    /// The Dock, scripts and logging out quit with an Apple event, which AppKit handles before `terminate(_:)`.
    var isQuitting: Bool {
        isTerminating || NSAppleEventManager.shared().currentAppleEvent?.eventID == AEEventID(kAEQuitApplication)
    }

    override func terminate(_ sender: Any?) {
        isTerminating = true
        defer { isTerminating = false }
        super.terminate(sender)
    }
}

/// The app's document controller, made first so it is the shared one.
final class DocumentController: NSDocumentController {
    override var defaultType: String? { UTType.montageProject.identifier }

    /// AppKit asks this as the app quits, before it saves the projects marked as edited. One changed a moment ago isn't
    /// marked yet, and saving one AppKit is still checking would hang.
    override var hasEditedDocuments: Bool {
        guard (NSApp as? Application)?.isQuitting == true else { return super.hasEditedDocuments }
        let documents = documents.compactMap { $0 as? ProjectDocument }
        repeat {
            documents.forEach { $0.endChangesBeforeQuitting() }
        } while documents.contains { $0.isChangeUnmarked }
        return super.hasEditedDocuments
    }
}
