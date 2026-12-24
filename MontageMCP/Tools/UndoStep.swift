import AppKit

/// An undo step of the user's is still open, so nothing was done.
struct StepUnfinished: Error {
    /// Starts over whenever a step is open, once it has had a moment to close, so what the user did meanwhile is taken into account.
    static func retrying<T: Sendable>(
        for patience: Duration = .seconds(2), isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T
    ) async throws -> T {
        let deadline = ContinuousClock.now + patience
        while true {
            try Task.checkCancellation()
            do {
                return try await body()
            } catch is StepUnfinished {
                guard ContinuousClock.now < deadline else {
                    throw ToolError("The user is in the middle of a change, so nothing was done. Try again in a moment.")
                }
                try await letStepFinish()
            }
        }
    }

    /// An idle app may leave the step open until its next event.
    @MainActor private static func letStepFinish() async throws {
        if let event = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            subtype: 0, data1: 0, data2: 0
        ) { NSApp?.postEvent(event, atStart: false) }
        try await Task.sleep(for: .milliseconds(10))
    }
}

extension UndoManager {
    /// Only the undo manager may close the step it opened for an event, or it fails when the event ends.
    func checkStepIsFinished() throws {
        guard groupingLevel == 0 else { throw StepUnfinished() }
    }

    /// Makes a change that comes with no event of its own as one undo step, or throws without making it.
    func asOwnStep(_ change: () -> Void) throws {
        try withoutEventGroups {
            beginUndoGrouping()
            change()
            endUndoGrouping()
        }
    }

    /// Undoes or redoes, leaving no step open for the next change to join, or throws without doing so.
    func step(back: Bool) throws {
        try withoutEventGroups { if back { undo() } else { redo() } }
    }

    private func withoutEventGroups(_ change: () -> Void) throws {
        try checkStepIsFinished()
        let original = groupsByEvent
        groupsByEvent = false
        defer { groupsByEvent = original }
        change()
    }
}
