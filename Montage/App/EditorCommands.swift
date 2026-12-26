import MontageEngine
import SwiftUI
import UIKit

/// The focused project's editor, and what its window shows, for the menu
/// bar's commands.
struct EditorCommandContext: Equatable {
    let editor: ProjectEditor
    let importMedia: () -> Void
    let importProject: () -> Void
    let export: () -> Void
    let showSettings: () -> Void

    /// By editor alone, or the menus and the editor's view update each other for ever.
    static func == (a: Self, b: Self) -> Bool { a.editor === b.editor }
}

extension FocusedValues {
    @Entry var editorCommands: EditorCommandContext?
}

/// The editor's commands in the iPad's menu bar, as the Mac's menus have
/// them, for the focused project.
struct EditorCommands: Commands {
    @FocusedValue(\.editorCommands) private var context

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Mac.Menu.Import") { context?.importMedia() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(context == nil)
            Button("Mac.Menu.ImportProject") { context?.importProject() }
                .disabled(context == nil)
            Button("Mac.Menu.Export") { context?.export() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(context.map { !$0.editor.canExport && ExportCenter.queue.jobs.isEmpty } ?? true)
            Button("Mac.Menu.ProjectSettings") { context?.showSettings() }
                .keyboardShortcut("j", modifiers: .command)
                .disabled(context == nil)
        }
        CommandGroup(replacing: .pasteboard) { pasteboard }
        CommandGroup(after: .pasteboard) { edits }
        CommandMenu("Menu.Timeline") { timeline }
    }

    private var editor: ProjectEditor? { context?.editor }

    /// Cut, Copy and Paste act on words being typed, as they always do, and
    /// on the timeline's clips otherwise.
    @ViewBuilder
    private var pasteboard: some View {
        Button("Mac.Menu.Cut") {
            if !TextResponder.send(#selector(UIResponderStandardEditActions.cut(_:))) { editor?.cutSelection() }
        }
        .keyboardShortcut("x", modifiers: .command)
        Button("Mac.Menu.Copy") {
            if !TextResponder.send(#selector(UIResponderStandardEditActions.copy(_:))) { editor?.copySelection() }
        }
        .keyboardShortcut("c", modifiers: .command)
        Button("Mac.Menu.Paste") {
            if !TextResponder.send(#selector(UIResponderStandardEditActions.paste(_:))) { editor?.paste() }
        }
        .keyboardShortcut("v", modifiers: .command)
        Menu("Edit.PasteAttributes") {
            ForEach(Array(ClipAttributes.choices.enumerated()), id: \.offset) { index, choice in
                if index == 0 {
                    Button(choice.title) { editor?.pasteAttributes(choice.attributes) }
                        .keyboardShortcut("v", modifiers: [.command, .option])
                } else {
                    Button(choice.title) { editor?.pasteAttributes(choice.attributes) }
                }
            }
        }
        .disabled(!(editor?.canPasteAttributes ?? false))
        Button("Edit.Duplicate") { editor?.duplicateSelection() }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(!(editor?.canCopy ?? false))
        Button("Mac.Menu.Delete") { editor?.deleteSelection() }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(!(editor?.canDelete ?? false))
        Button("Mac.Menu.SelectAll") {
            if !TextResponder.send(#selector(UIResponderStandardEditActions.selectAll(_:))) { editor?.selectAllClips() }
        }
        .keyboardShortcut("a", modifiers: .command)
    }

    @ViewBuilder
    private var edits: some View {
        Divider()
        Button("Edit.Split") { editor?.splitAtPlayhead() }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!(editor?.canSplit ?? false))
        Button("Edit.AddFreezeFrame") { editor?.addFreezeFrame() }
            .keyboardShortcut("f", modifiers: .option)
            .disabled(!(editor?.canAddFreezeFrame ?? false))
        Button("Edit.AddCrossDissolve") { editor?.addCrossDissolve() }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(!(editor?.canAddTransition ?? false))
        Button("Edit.DetachAudio") { editor?.detachAudio() }
            .keyboardShortcut("s", modifiers: [.command, .control, .shift])
            .disabled(!(editor?.canDetachAudio ?? false))
        Button("Edit.RippleDelete") { editor?.deleteSelection(ripple: true) }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])
            .disabled(!(editor?.canDelete ?? false))
        if editor?.canUnlink ?? false {
            Button("Edit.Unlink") { editor?.unlinkSelection() }
        } else {
            Button("Edit.Link") { editor?.linkSelection() }
                .disabled(!(editor?.canLink ?? false))
        }
        Divider()
        Button("Edit.AddMarker") { editor?.addMarkerAtPlayhead() }
            .disabled(!(editor?.playback.hasContent ?? false))
        Button("Marker.Previous") { editor?.goToPreviousMarker() }
            .keyboardShortcut(";", modifiers: .control)
            .disabled(editor?.project.markers.isEmpty ?? true)
        Button("Marker.Next") { editor?.goToNextMarker() }
            .keyboardShortcut("'", modifiers: .control)
            .disabled(editor?.project.markers.isEmpty ?? true)
        if let editor {
            Divider()
            Menu("Timeline.Captions") { CaptionMenuItems().environment(editor) }
        }
    }

    @ViewBuilder
    private var timeline: some View {
        let hasRange = editor?.markedRange != nil
        Button("Transport.MarkIn") { editor?.markIn() }
            .disabled(!(editor?.playback.hasContent ?? false))
        Button("Transport.MarkOut") { editor?.markOut() }
            .disabled(!(editor?.playback.hasContent ?? false))
        Button("Transport.PlayRange") { editor?.playMarkedRange(loops: false) }
            .disabled(!hasRange)
        Button("Transport.LoopRange") { editor?.playMarkedRange(loops: true) }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(!hasRange)
        Button("Transport.ClearRange") { editor?.clearMarkedRange() }
            .disabled(!hasRange)
        Button("Edit.DeleteRange") { editor?.deleteMarkedRange(ripple: false) }
            .disabled(!hasRange)
        Button("Edit.RippleDeleteRange") { editor?.deleteMarkedRange(ripple: true) }
            .disabled(!hasRange)
        Divider()
        Button("Timeline.ZoomIn") { editor?.timeline.zoom(by: 1.5) }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(editor == nil)
        Button("Timeline.ZoomOut") { editor?.timeline.zoom(by: 1 / 1.5) }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(editor == nil)
        Divider()
        if let timeline = editor?.timeline {
            Toggle("Timeline.Snapping", isOn: Binding { timeline.isSnapping } set: { timeline.isSnapping = $0 })
            Toggle("Timeline.SyncTracks", isOn: Binding { timeline.syncsTracks } set: { timeline.syncsTracks = $0 })
        }
    }
}

/// Sends an edit action to the text being typed in, returning whether any
/// is, even if it has nothing for the action to do.
@MainActor
private enum TextResponder {
    static func send(_ action: Selector) -> Bool {
        guard let responder = FirstResponder.current, responder is UITextInput else { return false }
        if responder.canPerformAction(action, withSender: nil) {
            UIApplication.shared.sendAction(action, to: responder, from: nil, for: nil)
        }
        return true
    }
}

@MainActor
private enum FirstResponder {
    static weak var found: UIResponder?

    static var current: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.recordAsFirstResponder), to: nil, from: nil, for: nil)
        return found
    }
}

extension UIResponder {
    @objc fileprivate func recordAsFirstResponder() {
        MainActor.assumeIsolated { FirstResponder.found = self }
    }
}
