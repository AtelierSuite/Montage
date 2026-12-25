import AppKit

/// Saving and closing straight after a change, or in the middle of one.
extension ProjectDocument {
    /// Makes what's been typed an undo step, confirming text still being composed. Fields put the rest in as it's typed.
    private func finishTyping() {
        for controller in windowControllers.compactMap({ $0 as? ProjectWindowController }) {
            guard let window = controller.window else { continue }
            for case let editor as NSTextView in TypingMonitor.shared.editors(in: window, besides: controller.libraryView)
            where editor.hasMarkedText() {
                let range = editor.markedRange()
                editor.insertText((editor.string as NSString).substring(with: range), replacementRange: range)
                editor.inputContext?.discardMarkedText()
            }
        }
        if editor.isTypingWords { endGesture() }
    }

    /// As an undo step of its own, over with at once, unless another is open.
    private func endGesture() {
        guard let baseline = editor.gestureBaseline else { return }
        let end = { [editor] in editor.endGesture() }
        guard baseline != editor.project else { return end() }
        do { try asOneUndoStep(end) } catch { end() }
    }

    /// The undo step made during an event ends just after it, but not while quitting, when AppKit would undo it to close
    /// the project. The undo manager still has one to end after the event, so an empty one takes its place.
    private func whenStepEnds(_ work: @escaping @MainActor () -> Void) {
        guard let undoManager, undoManager.groupingLevel > 0 else { return work() }
        if (NSApp as? Application)?.isQuitting == true {
            if undoManager.groupingLevel == 1 {
                undoManager.endUndoGrouping()
                undoManager.beginUndoGrouping()
            }
            return work()
        }
        RunLoop.main.perform { [self] in MainActor.assumeIsolated { whenStepEnds(work) } }
    }

    /// After a project's first change AppKit checks its file for a moment, which needs the main thread, so blocking it
    /// to wait for that, as saving and quitting do, would hang.
    private func whenIdle(_ work: @escaping @MainActor () -> Void) {
        whenStepEnds { [self] in
            performActivity(withSynchronousWaiting: false) { done in
                done()
                MainActor.assumeIsolated(work)
            }
        }
    }

    private func finishTypingThen(_ work: @escaping @MainActor () -> Void) {
        finishTyping()
        whenIdle(work)
    }

    override func save(_ sender: Any?) { finishTypingThen { super.save(sender) } }
    override func saveAs(_ sender: Any?) { finishTypingThen { super.saveAs(sender) } }
    override func duplicate(_ sender: Any?) { finishTypingThen { super.duplicate(sender) } }
    override func rename(_ sender: Any?) { finishTypingThen { super.rename(sender) } }
    override func move(_ sender: Any?) { finishTypingThen { super.move(sender) } }
    override func revertToSaved(_ sender: Any?) { finishTypingThen { super.revertToSaved(sender) } }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        isChangeUnmarked = false
    }

    /// Ends what's being typed or dragged, and has the project marked as edited for it, so AppKit doesn't close it unsaved.
    private func endChanges(then work: @escaping @MainActor () -> Void) {
        finishTyping()
        endGesture()
        editor.endPendingChanges()
        whenIdle { [self] in
            if isChangeUnmarked { updateChangeCount(.changeDone) }
            work()
        }
    }

    /// Does the same without returning before it's done, unless a sheet has to be answered first.
    func endChangesBeforeQuitting() {
        var isDone = false
        endChanges { isDone = true }
        while !isDone, windowForSheet?.attachedSheet == nil {
            RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.02))
        }
    }

    override func canClose(
        withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        nonisolated(unsafe) let (delegate, contextInfo) = (delegate, contextInfo)
        endChanges { super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo) }
    }

    /// Saves an agent's changes once AppKit is done with the project.
    func saveWhenIdle(to url: URL, ofType type: String, for operation: NSDocument.SaveOperationType) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            whenIdle { [self] in
                save(to: url, ofType: type, for: operation) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }
    }
}
