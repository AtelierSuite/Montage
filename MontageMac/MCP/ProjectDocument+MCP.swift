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

    /// Makes what the user left unfinished into undo steps of its own, apart from an agent's edit.
    func endUserChanges() {
        editor.endPendingChanges()
        guard let baseline = editor.gestureBaseline else { return }
        if baseline == editor.project { editor.endGesture() } else { asOneUndoStep { editor.endGesture() } }
    }

    /// Undo steps end with the event that made them, and a call comes with none: left open, a step would swallow the next change.
    func asOneUndoStep(_ change: () -> Void) {
        guard let manager = undoManager else { return change() }
        while manager.groupingLevel > 0 { manager.endUndoGrouping() }
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        change()
        manager.endUndoGrouping()
        manager.groupsByEvent = true
    }
}
