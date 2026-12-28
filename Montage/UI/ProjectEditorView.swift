import MontageEngine
import MontageFormats
import SwiftUI

/// A project open for editing. Laid out for iPhone first: the editor takes
/// the whole screen with its controls in a bar floating over the bottom, and
/// the library and inspector come up over it. With the room of an iPad, the
/// library stays beside the editor as a sidebar and the inspector as a
/// column on the other side.
struct ProjectEditorView: View {
    @Binding var document: MontageDocument
    /// Where the document is: set once it's first saved, and changed when
    /// it's renamed or moved.
    var fileURL: URL?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.undoManager) private var undoManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var editor: ProjectEditor
    @State private var importer: MediaImporter
    @State private var history = ProjectHistory()
    @State private var isShowingLibrary = false
    @State private var isShowingInspector = false
    @State private var isShowingFullscreen = false
    /// Whether the preview floats over the editor, picture in picture,
    /// rather than having its place in the layout.
    @State private var isPreviewFloating = false
    /// Whether the floating preview is on its way back into the editor,
    /// whose preview has its place again, waiting for it.
    @State private var isDockingPreview = false
    /// Where the preview's picture is on screen, for the floating preview to
    /// move out of and back into.
    @State private var previewFrame = CGRect.zero
    @State private var floatingLaunchFrame: CGRect?
    /// Where the full-screen player zooms out of.
    @Namespace private var previewTransition
    @State private var sidebarVisibility = NavigationSplitViewVisibility.all
    @State private var isShowingExport = false
    @State private var isShowingSettings = false
    @State private var isImportingProject = false
    @State private var isImportingMedia = false
    /// The document's location while it's being read from, for media in it.
    @State private var accessedURL: URL?

    init(document: Binding<MontageDocument>, fileURL: URL?) {
        _document = document
        self.fileURL = fileURL
        let media = document.wrappedValue.media
        media.packageURL = fileURL
        document.wrappedValue.cache.packageURL = fileURL
        let editor = ProjectEditor(
            project: document.wrappedValue.project, mediaResolver: media.resolver, cache: document.wrappedValue.cache
        )
        _editor = State(initialValue: editor)
        _importer = State(initialValue: MediaImporter(store: media, editor: editor))
    }

    var body: some View {
        layout
            .environment(editor)
            .environment(importer)
            .onAppear {
                attach(to: undoManager)
                // Every edit goes back into the document, which marks it
                // as changed so it's saved.
                editor.onChange = { [$document] project in $document.wrappedValue.project = project }
                // Each change put in the document is an undo step of SwiftUI's
                // own, so a control's changes are held until it's still, then
                // put in as one.
                editor.holdsCoalescedChanges = true
                editor.takeRefreshedBookmarks = { [media = document.media] in media.bookmarks.takeRefreshedBookmarks() }
                locateMedia(at: fileURL)
            }
            .onChange(of: undoManager) { _, undoManager in attach(to: undoManager) }
            // A change still held goes into the document before the app is left.
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { editor.endPendingChanges() }
            }
            // Closing the document; the player goes with the editor.
            .onDisappear {
                editor.endPendingChanges()
                editor.playback.pause()
                editor.stopMakingDerivedMedia()
            }
            // Reverting, or another device's changes arriving, replace the
            // document from outside the editor.
            .onChange(of: document.project) { _, project in editor.replace(with: project) }
            // Media is found in the package wherever it's moved to.
            .onChange(of: fileURL) { _, fileURL in locateMedia(at: fileURL) }
            .onChange(of: ObjectIdentifier(document.media)) { _, _ in locateMedia(at: fileURL) }
            #if DEBUG && ATELIER_SCREENSHOTS && targetEnvironment(simulator)
            .onChange(of: editor.playback.composition != nil, initial: true) {
                guard editor.playback.composition != nil else { return }
                editor.stageScreenshot()
                switch UserDefaults.standard.string(forKey: "ScreenshotStage") {
                case "library": isShowingLibrary = true
                case "export": isShowingExport = true
                case "layers", "titles", "mosaic": isShowingInspector = true
                case "settings": isShowingSettings = true
                case "float" where UIDevice.current.userInterfaceIdiom == .pad: setPreviewFloating(true)
                default: break
                }
            }
            #else
            .task(id: mediaDownload) { await downloadMedia() }
            #endif
            .focusedSceneValue(\.editorCommands, EditorCommandContext(
                editor: editor,
                importMedia: { isImportingMedia = true },
                importProject: { isImportingProject = true },
                export: { isShowingExport = true },
                showSettings: { isShowingSettings = true }
            ))
            .fileImporter(
                isPresented: $isImportingMedia, allowedContentTypes: MediaImporter.importableTypes,
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result { importer.importFiles(urls) }
            }
            .onDisappear {
                // Only the access is given up: the package is still where it is.
                accessedURL?.stopAccessingSecurityScopedResource()
                accessedURL = nil
            }
    }

    /// Tells the document's media where the package is, keeping access to a
    /// package from another app's storage for as long as it's open here.
    private func locateMedia(at url: URL?) {
        if accessedURL != url {
            accessedURL?.stopAccessingSecurityScopedResource()
            accessedURL = url?.startAccessingSecurityScopedResource() == true ? url : nil
        }
        document.media.packageURL = url
        document.cache.packageURL = url
        editor.mediaResolver = document.media.resolver
        importer.store = document.media
    }

    /// Brings the media of a package in iCloud down to the device, and has
    /// the editor play each file as it arrives. The project is read before
    /// its media, which comes down only when it's asked for, so until then
    /// the preview plays its clips as empty time.
    private func downloadMedia() async {
        guard fileURL != nil else { return }
        let media = document.media
        var items: [URL: MediaItem.ID] = [:]
        for item in editor.project.media {
            if let url = media.expectedURL(for: item) { items[url] = item.id }
        }
        for await url in UbiquitousDownload.download(Array(items.keys)) {
            guard let id = items[url] else { continue }
            await editor.mediaArrived([id])
        }
    }

    /// What `downloadMedia` is to bring down: again when the project moves or
    /// its media changes, as when another device's changes arrive.
    private struct MediaDownload: Equatable {
        var fileURL: URL?
        var media: [MediaLocation]
    }

    private var mediaDownload: MediaDownload {
        MediaDownload(fileURL: fileURL, media: document.project.media.map(\.location))
    }

    private func attach(to undoManager: UndoManager?) {
        editor.undoManager = undoManager
        history.attach(to: undoManager)
    }

    @ViewBuilder
    private var layout: some View {
        if horizontalSizeClass == .compact {
            editorArea
                .sheet(isPresented: $isShowingLibrary) { LibrarySheet() }
                .onChange(of: editor.timeline.revealedMediaID) { _, id in
                    if id != nil { isShowingLibrary = true }
                }
        } else {
            NavigationSplitView(columnVisibility: $sidebarVisibility) {
                LibraryView()
                    .navigationTitle("Library.Title")
            } detail: {
                editorArea
            }
            .onChange(of: editor.timeline.revealedMediaID) { _, id in
                if id != nil, sidebarVisibility == .detailOnly { sidebarVisibility = .all }
            }
        }
    }

    private var editorArea: some View {
        Group {
            if verticalSizeClass == .compact {
                // An iPhone held sideways: the preview and its controls in a
                // column, beside a timeline with the whole height.
                EditorView(showsPreview: !isPreviewFloating || isDockingPreview) {
                    EditorActionPanel(showLibrary: showLibrary, isShowingInspector: $isShowingInspector)
                }
                .background { floatingPreview }
            } else {
                EditorView(showsControlBar: false, showsPreview: !isPreviewFloating || isDockingPreview)
                    .background { floatingPreview }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        EditorActionBar(showLibrary: showLibrary, isShowingInspector: $isShowingInspector)
                            .padding(.bottom, 8)
                    }
            }
        }
        // The preview's playback controls are over it, with buttons to show it
        // full screen and to float it.
        .environment(\.expandPreview, PreviewAction { isShowingFullscreen = true })
        .environment(\.floatPreview, PreviewAction { setPreviewFloating(true) })
        .environment(\.previewFrameReporter, PreviewFrameReporter { previewFrame = $0 })
        .environment(\.hidesPreviewPicture, isDockingPreview)
        .environment(\.showsPlaybackOverlay, true)
        .environment(\.previewTransition, PreviewTransition(id: "preview", namespace: previewTransition))
        .fullScreenCover(isPresented: $isShowingFullscreen) {
            FullscreenPlayerView(playback: editor.playback)
                .navigationTransition(.zoom(sourceID: "preview", in: previewTransition))
        }
        .inspector(isPresented: $isShowingInspector) {
            #if DEBUG && ATELIER_SCREENSHOTS && targetEnvironment(simulator)
            ScrollViewReader { proxy in
                InspectorView()
                    .task {
                        if let effect = editor.timeline.editedMaskEffectID {
                            await Task.yield()
                            proxy.scrollTo(effect, anchor: .top)
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            #else
            InspectorView()
                .presentationDetents([.medium, .large])
            #endif
        }
        .toolbar { editorToolbar }
        .sheet(isPresented: $isShowingExport) {
            ExportSheet(editor: editor, title: projectTitle)
        }
        .sheet(isPresented: $isShowingSettings) {
            ProjectSettingsView()
                .environment(editor)
        }
        .projectInterchange(editor: editor, importer: importer, title: projectTitle, isImporting: $isImportingProject)
    }

    /// The floating preview, in a window over the whole app, while it
    /// floats. It goes full screen in its own window.
    @ViewBuilder
    private var floatingPreview: some View {
        if isPreviewFloating && editor.playback.hasContent {
            FloatingPreviewWindow(preview: FloatingPreview(
                playback: editor.playback, aspectRatio: previewAspectRatio,
                onDock: { setPreviewFloating(false) },
                // Clear of the bar along the bottom, where there is one.
                reservedBottom: verticalSizeClass == .compact ? 0 : 76,
                launchFrame: floatingLaunchFrame,
                dockFrame: isDockingPreview && previewFrame != .zero ? previewFrame : nil,
                // Sideways, the preview keeps to a rounded frame.
                dockedCornerRadius: verticalSizeClass == .compact ? 10 : 0,
                onDocked: {
                    isPreviewFloating = false
                    isDockingPreview = false
                }
            ))
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
    }

    /// Floats the preview out of the editor, from where it is, or sends it
    /// back: the editor makes room for it, and it moves in.
    private func setPreviewFloating(_ floating: Bool) {
        if floating {
            floatingLaunchFrame = previewFrame == .zero ? nil : previewFrame
            withAnimation(.spring(duration: 0.45, bounce: 0.12)) { isPreviewFloating = true }
        } else {
            previewFrame = .zero
            withAnimation(.spring(duration: 0.45, bounce: 0.12)) { isDockingPreview = true }
        }
    }

    /// The project's frame shape, or 16:9 if its settings have none.
    private var previewAspectRatio: Double {
        let size = editor.project.settings.renderSize
        return size.width > 0 && size.height > 0 ? size.width / size.height : 16 / 9
    }

    /// Opens the library, where it's not already beside the editor in an
    /// iPad's sidebar.
    private var showLibrary: (() -> Void)? {
        horizontalSizeClass == .compact ? { isShowingLibrary = true } : nil
    }

    /// The project's name, for the files exported from it.
    private var projectTitle: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Export.Untitled")
    }

    // MARK: - Toolbar

    private static let sourceCodeURL = URL(string: "https://github.com/AtelierSuite/Montage")!

    /// Undo and Redo, then the "…" menu, on the trailing edge of the bar.
    /// Everything else lives in the bar along the bottom.
    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        // Pinned to the trailing edge: as primary actions the bar would fold
        // Redo into its own overflow menu once it ran short of room.
        ToolbarItemGroup(placement: .topBarTrailing) {
            // Typing, or a control's held changes, end first, so they're
            // undone or redone as the one step they are.
            Button("Toolbar.Undo", systemImage: "arrow.uturn.backward") {
                editor.endPendingChanges()
                history.undo()
            }
                .disabled(!history.canUndo && editor.timeline.editedTextClipID == nil)
                .keyboardShortcut("z", modifiers: .command)
                .accessibilityIdentifier("undo")
            Button("Toolbar.Redo", systemImage: "arrow.uturn.forward") {
                editor.endPendingChanges()
                history.redo()
            }
                .disabled(!history.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .accessibilityIdentifier("redo")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) { moreMenu }
    }

    /// The "…" menu. A menu of its own rather than secondary actions, which an
    /// iPad's document bar lays out across the middle instead of folding away.
    private var moreMenu: some View {
        Menu("Toolbar.More", systemImage: "ellipsis") {
            Section {
                // Nothing to export until there's a timeline to render, but
                // the exports already under way can still be seen.
                Button("Toolbar.Export", systemImage: "square.and.arrow.up") { isShowingExport = true }
                    .disabled(!editor.canExport && ExportCenter.queue.jobs.isEmpty)
                Button("Toolbar.ImportProject", systemImage: "square.and.arrow.down") { isImportingProject = true }
            }
            Section {
                Button("ProjectSettings.Title", systemImage: "rectangle.ratio.16.to.9") { isShowingSettings = true }
            }
            Section {
                Link(destination: Self.sourceCodeURL) {
                    Label("Toolbar.SourceCode", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }
        }
        .accessibilityIdentifier("more")
    }
}

/// The library over the editor, on an iPhone. It's pulled down while media
/// is dragged out of it, so the timeline it's going to is in sight, and back
/// up once it's put down.
///
/// The sheet is moved through UIKit: once it's up, SwiftUI doesn't pass a
/// changed detent selection on to it.
private struct LibrarySheet: View {
    @Environment(ProjectEditor.self) private var editor
    @State private var sheet = SheetHandle()
    /// How far the sheet's pulled up: half way to begin with. A sheet given
    /// no selection starts at its smallest.
    @State private var detent = PresentationDetent.medium
    /// Where the sheet was before a drag pulled it down, to go back to.
    @State private var detentBeforeDrag: UISheetPresentationController.Detent.Identifier?

    /// Pulled down to its bar, out of the timeline's way.
    private static let minimized = PresentationDetent.height(120)

    var body: some View {
        NavigationStack {
            LibraryView()
                .navigationTitle("Library.Title")
                .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([Self.minimized, .medium, .large], selection: $detent)
        // Pulled down, the timeline above it can be used, and takes the
        // media dragged out of it.
        .presentationBackgroundInteraction(.enabled(upThrough: Self.minimized))
        .background { SheetFinder(handle: sheet) }
        .onChange(of: editor.timeline.isDraggingMedia) { _, isDragging in minimize(isDragging) }
    }

    private func minimize(_ isDragging: Bool) {
        guard let controller = sheet.controller else { return }
        let current = controller.selectedDetentIdentifier ?? .medium
        // The smallest is the one that's neither of the system's.
        guard let minimized = controller.detents.map(\.identifier).first(where: { $0 != .medium && $0 != .large })
        else { return }
        if isDragging {
            guard current != minimized else { return }
            detentBeforeDrag = current
            controller.animateChanges { controller.selectedDetentIdentifier = minimized }
        } else if let previous = detentBeforeDrag {
            detentBeforeDrag = nil
            guard current == minimized else { return }
            controller.animateChanges { controller.selectedDetentIdentifier = previous }
        }
    }
}

/// The UIKit controller presenting a sheet, once its content is on screen.
private final class SheetHandle {
    weak var controller: UISheetPresentationController?
}

/// Finds the sheet the view it's put behind is in.
private struct SheetFinder: UIViewControllerRepresentable {
    let handle: SheetHandle

    func makeUIViewController(context: Context) -> Finder {
        Finder(handle: handle)
    }

    func updateUIViewController(_ controller: Finder, context: Context) {}

    final class Finder: UIViewController {
        let handle: SheetHandle

        init(handle: SheetHandle) {
            self.handle = handle
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            handle.controller = sheetPresentationController
        }
    }
}
