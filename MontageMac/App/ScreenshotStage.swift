#if DEBUG
import AppKit
import CoreMedia

/// Sets the scene for an App Store screenshot, driven by
/// `Assets/App Store/capture-mac.sh`, which opens a sample project with
/// `-ScreenshotStage <name>`, `-ScreenshotTime`, `-ScreenshotSelect` and
/// `-ScreenshotAppearance`, and captures the windows once it is ready.
///
/// Debug builds only: everything here is for the screenshots, and is never
/// meant to run for anyone else.
@MainActor
enum ScreenshotStage {
    static var requested: String? { UserDefaults.standard.string(forKey: "ScreenshotStage") }

    /// The window size a 2880 × 1800 capture needs on a Retina display.
    private static let windowSize = NSSize(width: 1440, height: 900)

    static func stage(_ name: String) {
        guard let document = NSApp.orderedDocuments.first as? ProjectDocument,
              let windowController = document.windowControllers.first as? ProjectWindowController,
              let window = windowController.window else {
            // The project is still opening.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { stage(name) }
            return
        }

        // On the Retina display, where the window is drawn at twice its size.
        let screen = NSScreen.screens.max { $0.backingScaleFactor < $1.backingScaleFactor } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            window.setFrame(NSRect(origin: NSPoint(x: visible.minX + 20, y: visible.maxY - windowSize.height - 20),
                                   size: windowSize), display: true)
        }
        let isDark = UserDefaults.standard.string(forKey: "ScreenshotAppearance") == "dark"
        NSApp.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        document.editor.stageScreenshot()

        // In front, so the window is drawn active, once the media has loaded.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            // Out of the library's search field, which takes focus on opening.
            window.makeFirstResponder(nil)
            // Titled as on a Mac that hides extensions, which is how most are
            // set, whatever this one's Finder shows. Without its represented
            // file, as the title bar shows that file's name in place of the
            // title, and kept so, as the document now and then sets both again.
            if let url = document.fileURL {
                let title = url.deletingPathExtension().lastPathComponent
                retitle(window, title)
                titleObservation = window.observe(\.title) { window, _ in
                    MainActor.assumeIsolated { retitle(window, title) }
                }
            }
            if name.hasSuffix("export") {
                #if ATELIER_SCREENSHOTS
                windowController.exportToPhotos(nil)
                #else
                windowController.exportMovie(nil)
                #endif
            }
            #if ATELIER_SCREENSHOTS
            if name.hasSuffix("settings") { windowController.showProjectSettings(nil) }
            window.contentView?.layoutSubtreeIfNeeded()
            window.attachedSheet?.contentView?.layoutSubtreeIfNeeded()
            ScreenshotWindow.staged()
            #endif
            if name.hasSuffix("mosaic") || name.hasSuffix("effects"), let content = window.contentView {
                scrollInspectorToEnd(in: content)
            }
        }
    }

    private static var titleObservation: NSKeyValueObservation?

    private static func retitle(_ window: NSWindow, _ title: String) {
        guard window.title != title || window.representedURL != nil else { return }
        window.representedURL = nil
        window.title = title
    }

    /// Scrolls the inspector, the rightmost scroll view, to its end, where the
    /// clip's last effect and its mask are, past the layer's settings.
    private static func scrollInspectorToEnd(in view: NSView) {
        let inspector = scrollViews(in: view).max {
            $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
        }
        guard let inspector, let document = inspector.documentView else { return }
        let visible = inspector.contentView.bounds.height
        document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.bounds.height - visible : 0))
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { subview in (subview as? NSScrollView).map { [$0] } ?? scrollViews(in: subview) }
    }
}
#endif
