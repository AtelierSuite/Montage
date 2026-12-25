import AppKit

extension ProjectDocument {
    /// Throws while the user is in the middle of something an agent's edit would get in the way of.
    func checkFreeToEdit() throws {
        let controllers = windowControllers.compactMap { $0 as? ProjectWindowController }
        let isTyping = editor.timeline.editedTextClipID != nil || controllers.contains {
            // The library's search changes nothing in the project.
            guard let window = $0.window else { return false }
            return TypingMonitor.shared.isTyping(in: window, besides: $0.libraryView)
        }
        guard !isTyping else {
            throw ToolError("The user is typing in \(name). Ask them to finish and click the timeline, then try again.")
        }
        guard controllers.allSatisfy({ $0.window?.attachedSheet == nil }) else {
            throw ToolError("\(name) has a dialog open. Ask the user to close it, then try again.")
        }
        guard editor.gestureActionName == nil || NSEvent.pressedMouseButtons == 0 else {
            throw ToolError("The user is dragging something in \(name). Try again in a moment.")
        }
    }

    /// Makes what the user left unfinished into an undo step of its own, apart from an agent's edit.
    /// Throws without doing so while another of their steps is open.
    func endUserChanges() throws {
        try undoManager?.checkStepIsFinished()
        let end = { [editor] in
            editor.endPendingChanges()
            editor.endGesture()
        }
        if let baseline = editor.gestureBaseline, baseline != editor.project { try asOneUndoStep(end) } else { end() }
    }

    func asOneUndoStep(_ change: () -> Void) throws {
        if let undoManager { try undoManager.asOwnStep(change) } else { change() }
    }
}
