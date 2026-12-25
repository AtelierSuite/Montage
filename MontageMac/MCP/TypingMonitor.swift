import AppKit

/// Knows where the user has started typing, as opposed to only having put the insertion point there.
@MainActor
final class TypingMonitor {
    static let shared = TypingMonitor()

    private let editors = NSHashTable<NSText>.weakObjects()

    private init() {
        for (name, isTyping) in [(NSText.didBeginEditingNotification, true), (NSText.didEndEditingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
                let editor = notification.object as? NSText
                MainActor.assumeIsolated {
                    guard let self, let editor else { return }
                    if isTyping { self.editors.add(editor) } else { self.editors.remove(editor) }
                }
            }
        }
    }

    /// Whether text is being typed in a window, or in a popover of its own, and hasn't been left yet. Typing in `ignored` doesn't count.
    func isTyping(in window: NSWindow, besides ignored: NSView?) -> Bool {
        !editors(in: window, besides: ignored).isEmpty
    }

    func editors(in window: NSWindow, besides ignored: NSView?) -> Set<NSText> {
        // Text still being composed isn't reported as begun.
        let composing = ([window] + (window.childWindows ?? [])).compactMap { $0.firstResponder as? NSTextView }.filter { $0.hasMarkedText() }
        return Set(editors.allObjects + composing).filter { editor in
            guard let own = editor.window, own.firstResponder === editor else { return false }
            if let ignored, editor.isDescendant(of: ignored) { return false }
            return sequence(first: own, next: \.parent).contains { $0 === window }
        }
    }
}
