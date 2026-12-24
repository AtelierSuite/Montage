import AppKit
import Testing

@MainActor
struct UndoStepTests {
    private final class Text { var value = "" }

    private final class Document: NSDocument {
        nonisolated override class var autosavesInPlace: Bool { false }
        override func data(ofType typeName: String) throws -> Data { Data() }
    }

    private let manager = UndoManager()
    private let text = Text()

    private func append(_ letter: String) {
        let old = text.value
        text.value += letter
        register(old)
    }

    private func register(_ old: String) {
        manager.registerUndo(withTarget: text) { [self] text in
            MainActor.assumeIsolated {
                let current = text.value
                text.value = old
                register(current)
            }
        }
    }

    private func finishStep() async throws {
        for _ in 0..<200 where manager.groupingLevel > 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(manager.groupingLevel == 0)
    }

    private func expect(_ values: [String], back: Bool) throws {
        for value in values {
            try manager.step(back: back)
            #expect(text.value == value)
            #expect(manager.groupingLevel == 0 && manager.groupsByEvent)
        }
        #expect(back ? !manager.canUndo : !manager.canRedo)
    }

    @Test func keepsEveryChangeAStepOfItsOwn() async throws {
        append("a")
        #expect(throws: StepUnfinished.self) { try manager.asOwnStep { append("X") } }
        #expect(throws: StepUnfinished.self) { try manager.step(back: true) }
        #expect(text.value == "a" && manager.groupingLevel == 1)
        try await finishStep()

        for letter in ["B", "C"] { try manager.asOwnStep { append(letter) } }
        append("d")
        try await finishStep()
        try expect(["aBC", "aB", "a", ""], back: true)
        try expect(["a", "aB", "aBC", "aBCd"], back: false)
    }

    @Test func leavesNothingOpenForTheNextChangeToJoin() async throws {
        for letter in ["A", "B"] { try manager.asOwnStep { append(letter) } }
        try manager.step(back: true)
        append("c")
        try await finishStep()
        try expect(["A", ""], back: true)

        try manager.step(back: false)
        append("d")
        try await finishStep()
        try expect(["A", ""], back: true)
    }

    @Test(.timeLimit(.minutes(1))) func savesWhatTheUserThenTheAgentChanged() async throws {
        let document = Document()
        document.undoManager = manager
        append("a")
        try await StepUnfinished.retrying { try manager.asOwnStep { append("B") } }
        #expect(text.value == "aB" && document.isDocumentEdited)

        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try await document.save(to: url, ofType: "public.plain-text", for: .saveAsOperation)
        #expect(!document.isDocumentEdited)
        try manager.step(back: true)
        #expect(text.value == "a" && document.isDocumentEdited)
    }
}
