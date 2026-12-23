import AppKit
import MontageEngine
import MontageFormats
import SwiftUI
import UniformTypeIdentifiers

/// A project's window: the library in the sidebar, the editor beside it,
/// and the inspector on the other side.
@MainActor
final class ProjectWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSMenuItemValidation, NSToolbarItemValidation {
    private let splitViewController = NSSplitViewController()

    private static let exportItem = NSToolbarItem.Identifier("Export")

    let editor: ProjectEditor
    private let importer: MediaImporter
    /// Brings in projects from other editors, with their media staged
    /// where the library's imports are.
    private(set) lazy var projectImport = ProjectImport(editor: editor) { [importer] in importer.store }

    init(editor: ProjectEditor, importer: MediaImporter) {
        self.editor = editor
        self.importer = importer
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true
        )
        window.minSize = NSSize(width: 720, height: 480)
        window.tabbingMode = .preferred
        window.toolbarStyle = .unified
        super.init(window: window)
        window.delegate = self

        let library = NSSplitViewItem(sidebarWithViewController: hosting(LibraryView()))
        library.minimumThickness = 200
        library.maximumThickness = 320
        let center = NSSplitViewItem(viewController: hosting(EditorView()))
        center.minimumThickness = 480
        let inspector = NSSplitViewItem(inspectorWithViewController: hosting(InspectorView()))
        inspector.minimumThickness = 240
        inspector.maximumThickness = 360
        splitViewController.splitViewItems = [library, center, inspector]
        editor.showLibrary = { [weak library] in
            if library?.isCollapsed == true { library?.animator().isCollapsed = false }
        }
        splitViewController.splitView.autosaveName = "ProjectWindow"
        window.contentViewController = splitViewController

        let toolbar = NSToolbar(identifier: "Project")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar

        window.setContentSize(NSSize(width: 1280, height: 800))
        window.center()
        windowFrameAutosaveName = "Project"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The project's name: what exports are named after, and what an import
    /// report is titled without a better one. Taken from the file's name
    /// rather than the document's display name, which has the extension
    /// when Finder shows every extension.
    var documentTitle: String {
        guard let document = document as? NSDocument else { return String(localized: "Export.Untitled") }
        return document.fileURL?.deletingPathExtension().lastPathComponent ?? document.displayName
    }

    /// A SwiftUI view as a pane of the window, sized by the split view
    /// rather than sizing the window to itself.
    private func hosting(_ view: some View) -> NSViewController {
        let controller = NSHostingController(rootView: view.environment(editor).environment(importer))
        controller.sizingOptions = []
        return controller
    }

    // MARK: - Importing

    /// File > Import, and the library's Import button: chooses files to
    /// copy into the project.
    @objc func importMedia(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MediaImporter.importableTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Library.Import")
        panel.accessoryView = Self.referenceOption()
        panel.isAccessoryViewDisclosed = true
        panel.beginSheetModal(for: window) { [importer] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated { importer.importFiles(panel.urls) }
        }
    }

    /// The open panel's choice to leave files where they are, kept for next
    /// time, and for files dragged in from the Finder.
    private static func referenceOption() -> NSView {
        let checkbox = NSButton(checkboxWithTitle: String(localized: "Mac.Import.ReferenceInPlace"), target: nil, action: nil)
        checkbox.bind(.value, to: NSUserDefaultsController.shared,
                      withKeyPath: "values.\(MediaImporter.referencesFilesInPlaceKey)", options: nil)
        checkbox.toolTip = String(localized: "Mac.Import.ReferenceInPlace.Help")
        checkbox.sizeToFit()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: checkbox.frame.width + 40, height: checkbox.frame.height + 20))
        checkbox.setFrameOrigin(NSPoint(x: 20, y: 10))
        container.addSubview(checkbox)
        return container
    }

    // MARK: - Inserting

    @objc func insertTextLayer(_ sender: Any?) { editor.addText() }

    /// Insert > Shape: the menu item's tag is the shape's place in the list.
    @objc func insertShapeLayer(_ sender: Any?) {
        let kinds = ShapeContent.Kind.allCases
        let index = (sender as? NSMenuItem)?.tag ?? 0
        editor.addShape(kinds.indices.contains(index) ? kinds[index] : .rectangle)
    }

    /// Insert > Image: chooses images to import and put at the playhead.
    @objc func insertImageLayer(_ sender: Any?) {
        guard let window else { return }
        let time = editor.insertionTime
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Mac.Menu.InsertImage.Prompt")
        panel.beginSheetModal(for: window) { [importer] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated { importer.importFiles(panel.urls, placingAt: time) }
        }
    }

    // MARK: - Captions

    @objc func insertCaption(_ sender: Any?) { editor.addCaption() }
    @objc func generateCaptions(_ sender: Any?) { editor.timeline.captionFileRequest = .generate }
    @objc func importCaptions(_ sender: Any?) { editor.timeline.captionFileRequest = .read }
    /// File > Export Captions: the menu item's tag is the file kind's place.
    @objc func exportCaptions(_ sender: Any?) {
        let files = CaptionFile.allCases
        let index = (sender as? NSMenuItem)?.tag ?? 0
        editor.timeline.captionFileRequest = .write(files.indices.contains(index) ? files[index] : .srt)
    }

    // MARK: - Exporting

    /// File > Export, and the toolbar's Export button.
    @objc func exportMovie(_ sender: Any?) {
        guard let window, editor.canExport else { return }
        ExportSavePanel.begin(for: window, editor: editor, title: documentTitle)
    }

    /// File > Export to Photos.
    @objc func exportToPhotos(_ sender: Any?) {
        guard let window, editor.canExport else { return }
        ExportSavePanel.beginForPhotos(for: window, editor: editor, title: documentTitle)
    }

    // MARK: - Settings

    /// File > Project Settings: the frame size, rate and colours, in a sheet.
    @objc func showProjectSettings(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.contentViewController = NSHostingController(rootView: ProjectSettingsView { [weak window, weak sheet] in
            if let sheet { window?.endSheet(sheet) }
        }.environment(editor))
        window.beginSheet(sheet)
    }

    // MARK: - Editing

    /// Edit > Copy, Cut and Paste, when no text takes them first: clips.
    @objc func copy(_ sender: Any?) { editor.copySelection() }
    @objc func cut(_ sender: Any?) { editor.cutSelection() }
    @objc func paste(_ sender: Any?) { editor.paste() }
    @objc func duplicateClips(_ sender: Any?) { editor.duplicateSelection() }
    /// Edit > Paste Attributes: the menu item's tag is the choice's place.
    @objc func pasteAttributes(_ sender: Any?) {
        let choices = ClipAttributes.choices
        let index = (sender as? NSMenuItem)?.tag ?? 0
        editor.pasteAttributes(choices.indices.contains(index) ? choices[index].attributes : .all)
    }
    /// Edit > Delete, when no text takes it first: the selected clips.
    @objc func delete(_ sender: Any?) { editor.deleteSelection() }
    @objc func rippleDelete(_ sender: Any?) { editor.deleteSelection(ripple: true) }
    /// Edit > Select All, when no text takes it first: every clip.
    override func selectAll(_ sender: Any?) { editor.selectAllClips() }
    @objc func splitClips(_ sender: Any?) { editor.splitAtPlayhead() }
    @objc func addFreezeFrame(_ sender: Any?) { editor.addFreezeFrame() }
    @objc func detachAudio(_ sender: Any?) { editor.detachAudio() }
    @objc func addMarker(_ sender: Any?) { editor.addMarkerAtPlayhead() }
    @objc func deleteMarkedRange(_ sender: Any?) { editor.deleteMarkedRange(ripple: false) }
    @objc func rippleDeleteMarkedRange(_ sender: Any?) { editor.deleteMarkedRange(ripple: true) }
    @objc func playMarkedRange(_ sender: Any?) { editor.playMarkedRange(loops: false) }
    @objc func loopMarkedRange(_ sender: Any?) { editor.playMarkedRange(loops: true) }
    @objc func clearMarkedRange(_ sender: Any?) { editor.clearMarkedRange() }
    @objc func addCrossDissolve(_ sender: Any?) { editor.addCrossDissolve() }
    /// Hides the selected clips' video tracks, or shows them if all are hidden.
    @objc func toggleTrackHidden(_ sender: Any?) {
        let ids = editor.selectedVideoTrackIDs
        editor.setTracksHidden(ids, !editor.areTracksHidden(ids))
    }
    @objc func toggleTrackMuted(_ sender: Any?) {
        let ids = editor.selectedTrackIDs
        editor.setTracksMuted(ids, !editor.areTracksMuted(ids))
    }
    @objc func goToPreviousMarker(_ sender: Any?) { editor.goToPreviousMarker() }
    @objc func goToNextMarker(_ sender: Any?) { editor.goToNextMarker() }
    @objc func goToPreviousKeyframe(_ sender: Any?) { editor.goToPreviousKeyframe() }
    @objc func goToNextKeyframe(_ sender: Any?) { editor.goToNextKeyframe() }
    @objc func toggleSnapping(_ sender: Any?) { editor.timeline.isSnapping.toggle() }
    @objc func toggleSyncTracks(_ sender: Any?) { editor.timeline.syncsTracks.toggle() }
    @objc func toggleLink(_ sender: Any?) {
        if editor.canUnlink { editor.unlinkSelection() } else { editor.linkSelection() }
    }
    @objc func zoomInTimeline(_ sender: Any?) { editor.timeline.zoom(by: 1.5) }
    @objc func zoomOutTimeline(_ sender: Any?) { editor.timeline.zoom(by: 1 / 1.5) }
    @objc func toggleProxies(_ sender: Any?) { editor.usesProxies.toggle() }
    @objc func toggleSafeAreaGuides(_ sender: Any?) { PreviewSettings.shared.showsSafeAreaGuides.toggle() }

    /// What the menus can't do while words are typed in the preview: the
    /// keys would edit the timeline or move the playhead from under them.
    private static let unavailableWhileTyping: Set<Selector> = [
        #selector(splitClips(_:)), #selector(addFreezeFrame(_:)), #selector(detachAudio(_:)), #selector(rippleDelete(_:)), #selector(delete(_:)),
        #selector(addMarker(_:)), #selector(goToPreviousKeyframe(_:)), #selector(goToNextKeyframe(_:)),
        #selector(goToPreviousMarker(_:)), #selector(goToNextMarker(_:)), #selector(copy(_:)), #selector(cut(_:)),
        #selector(paste(_:)), #selector(duplicateClips(_:)), #selector(pasteAttributes(_:)),
        #selector(deleteMarkedRange(_:)), #selector(rippleDeleteMarkedRange(_:)), #selector(playMarkedRange(_:)),
        #selector(addCrossDissolve(_:)), #selector(toggleTrackHidden(_:)), #selector(toggleTrackMuted(_:)),
    ]

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if editor.timeline.editedTextClipID != nil, let action = menuItem.action,
           Self.unavailableWhileTyping.contains(action) { return false }
        switch menuItem.action {
        case #selector(exportMovie(_:)), #selector(exportToPhotos(_:)), #selector(exportTimeline(_:)):
            return editor.canExport
        case #selector(importProject(_:)): return !projectImport.isImporting
        case #selector(delete(_:)), #selector(rippleDelete(_:)): return editor.canDelete
        case #selector(copy(_:)), #selector(cut(_:)), #selector(duplicateClips(_:)): return editor.canCopy
        case #selector(paste(_:)): return editor.canPaste
        case #selector(pasteAttributes(_:)): return editor.canPasteAttributes
        case #selector(splitClips(_:)): return editor.canSplit
        case #selector(addFreezeFrame(_:)): return editor.canAddFreezeFrame
        case #selector(detachAudio(_:)): return editor.canDetachAudio
        case #selector(addMarker(_:)): return editor.playback.hasContent
        case #selector(insertCaption(_:)): return editor.canAddCaption
        case #selector(generateCaptions(_:)): return editor.canExport
        case #selector(exportCaptions(_:)): return !editor.project.captions.isEmpty
        case #selector(deleteMarkedRange(_:)), #selector(rippleDeleteMarkedRange(_:)), #selector(playMarkedRange(_:)),
             #selector(loopMarkedRange(_:)), #selector(clearMarkedRange(_:)):
            return editor.markedRange != nil
        case #selector(addCrossDissolve(_:)): return editor.canAddTransition
        case #selector(toggleTrackHidden(_:)):
            let ids = editor.selectedVideoTrackIDs
            menuItem.title = String(localized: editor.areTracksHidden(ids) ? "Timeline.Track.Show" : "Timeline.Track.Hide")
            return !ids.isEmpty
        case #selector(toggleTrackMuted(_:)):
            let ids = editor.selectedTrackIDs
            menuItem.title = String(localized: editor.areTracksMuted(ids) ? "Timeline.Track.Unmute" : "Timeline.Track.Mute")
            return !ids.isEmpty
        case #selector(goToPreviousMarker(_:)): return editor.previousMarker != nil
        case #selector(goToNextMarker(_:)): return editor.nextMarker != nil
        case #selector(goToPreviousKeyframe(_:)): return editor.previousKeyframeTime != nil
        case #selector(goToNextKeyframe(_:)): return editor.nextKeyframeTime != nil
        case #selector(toggleSnapping(_:)):
            menuItem.state = editor.timeline.isSnapping ? .on : .off
            return true
        case #selector(toggleSyncTracks(_:)):
            menuItem.state = editor.timeline.syncsTracks ? .on : .off
            return true
        case #selector(toggleLink(_:)):
            menuItem.title = String(localized: editor.canUnlink ? "Edit.Unlink" : "Edit.Link")
            return editor.canUnlink || editor.canLink
        case #selector(toggleProxies(_:)):
            menuItem.state = editor.usesProxies ? .on : .off
            return true
        case #selector(toggleSafeAreaGuides(_:)):
            menuItem.state = PreviewSettings.shared.showsSafeAreaGuides ? .on : .off
            return true
        default: return true
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.action == #selector(exportMovie(_:)) { return editor.canExport }
        return true
    }

    // MARK: - Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.exportItem,
         .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.exportItem:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = String(localized: "Toolbar.Export")
            item.toolTip = item.label
            item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: item.label)
            // Enabled once there's a timeline to render.
            item.target = self
            item.action = #selector(exportMovie(_:))
            return item
        default:
            return NSToolbarItem(itemIdentifier: itemIdentifier)
        }
    }
}
