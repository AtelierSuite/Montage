import AppKit
import SwiftUI

/// Montage > Settings.
@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: MCPSettingsView(server: .shared, folders: MCPServer.shared.folders))
        window.title = String(localized: "Mac.Settings.Title")
        window.setContentSize(NSSize(width: 520, height: 560))
        window.center()
        super.init(window: window)
        windowFrameAutosaveName = "Settings"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
