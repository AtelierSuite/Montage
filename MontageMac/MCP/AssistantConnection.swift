import AppKit
import Network
import Security

/// Lets AI assistants on this Mac edit the open projects over MCP. Off until turned on from the Tools menu.
@MainActor
final class AssistantConnection: NSObject, NSMenuItemValidation, NSMenuDelegate {
    static let shared = AssistantConnection()

    private static let port: UInt16 = 48128
    private static let enabledKey = "AssistantConnection.Enabled"
    private nonisolated static let readOnlyKey = "AssistantConnection.ReadOnly"

    private let folders = AssistantFolders()
    private let foldersMenu = NSMenu(title: String(localized: "Assistants.Folders"))
    private var token = MCPToken.load() ?? MCPToken.make()
    private var server: HTTPServer?
    private var isStarting = false

    private var url: String { "http://127.0.0.1:\(Self.port)\(MCPService.path)" }

    private var service: MCPService {
        MCPService(
            name: "Montage", version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            instructions: Self.instructions, token: token, tools: AppTools(folders: folders).all,
            isReadOnly: { UserDefaults.standard.bool(forKey: Self.readOnlyKey) }
        )
    }

    // MARK: - Running

    func startIfEnabled() {
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { return }
        Task { try? await start() }
    }

    /// Returns once connections are being taken, or throws, such as when another app has the port.
    private func start() async throws {
        guard server == nil, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        let server = try HTTPServer(port: Self.port) { [weak self] request in
            // Kept from napping while it works, as it's usually behind the assistant's own app.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "MCP")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            return await self?.service.respond(to: request) ?? HTTPResponse(status: 404)
        }
        let (states, continuation) = AsyncStream.makeStream(of: NWListener.State.self)
        server.start { state in
            continuation.yield(state)
            if case .cancelled = state { continuation.finish() }
        }
        for await state in states {
            if case .ready = state { break }
            if let error = Self.failure(in: state) {
                server.stop()
                throw error
            }
        }
        self.server = server
        Task { [weak self] in
            for await state in states where Self.failure(in: state) != nil {
                server.stop()
                if self?.server === server { self?.server = nil }
                return
            }
        }
    }

    private nonisolated static func failure(in state: NWListener.State) -> NWError? {
        switch state {
        case .failed(let error), .waiting(let error): error
        default: nil
        }
    }

    // MARK: - Menu

    static func menu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Assistants.Menu"))
        menu.addItem(MainMenu.item(String(localized: "Assistants.Allow"), #selector(toggle(_:))))
        menu.addItem(MainMenu.item(String(localized: "Assistants.ReadOnly"), #selector(toggleReadOnly(_:))))
        shared.foldersMenu.delegate = shared
        menu.addItem(MainMenu.submenu(shared.foldersMenu))
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(String(localized: "Assistants.CopyCommand"), #selector(copyCommand(_:))))
        menu.addItem(MainMenu.item(String(localized: "Assistants.CopyConfiguration"), #selector(copyConfiguration(_:))))
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(String(localized: "Assistants.ResetKey"), #selector(resetKey(_:))))
        for item in menu.items where item.submenu == nil { item.target = shared }
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for folder in folders.folders {
            let remove = MainMenu.item(String(localized: "Assistants.Folders.Remove"), #selector(removeFolder(_:)))
            remove.target = self
            remove.representedObject = folder.path
            let submenu = NSMenu(title: folder.path)
            submenu.addItem(remove)
            menu.addItem(MainMenu.submenu(submenu))
        }
        if !folders.folders.isEmpty { menu.addItem(.separator()) }
        let add = MainMenu.item(String(localized: "Assistants.Folders.Add"), #selector(addFolder(_:)))
        add.target = self
        menu.addItem(add)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggle(_:)):
            item.state = server == nil ? .off : .on
            return !isStarting
        case #selector(toggleReadOnly(_:)):
            item.state = UserDefaults.standard.bool(forKey: Self.readOnlyKey) ? .on : .off
            return true
        case #selector(addFolder(_:)), #selector(removeFolder(_:)):
            return true
        default:
            return server != nil
        }
    }

    @objc private func toggle(_ sender: Any?) {
        if let server {
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            server.stop()
            self.server = nil
            return
        }
        guard confirm("Assistants.Allow.Title", "Assistants.Allow.Message", button: "Assistants.Allow.Confirm") else { return }
        Task {
            do {
                try await start()
                UserDefaults.standard.set(true, forKey: Self.enabledKey)
            } catch {
                let message = String(format: String(localized: "Assistants.Failed.Message"), String(Self.port))
                warn(String(localized: "Assistants.Failed.Title"), message)
            }
        }
    }

    @objc private func toggleReadOnly(_ sender: Any?) {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: Self.readOnlyKey), forKey: Self.readOnlyKey)
    }

    @objc private func copyCommand(_ sender: Any?) {
        copy("claude mcp add --scope user --transport http montage \(url) --header \"Authorization: Bearer \(token)\"")
    }

    @objc private func copyConfiguration(_ sender: Any?) {
        let configuration: JSON = ["mcpServers": ["montage": [
            "type": "http", "url": .string(url), "headers": ["Authorization": .string("Bearer " + token)],
        ]]]
        copy(configuration.text)
    }

    /// Shuts out every assistant set up so far.
    @objc private func resetKey(_ sender: Any?) {
        guard confirm("Assistants.ResetKey.Title", "Assistants.ResetKey.Message", button: "Assistants.ResetKey.Confirm") else { return }
        token = MCPToken.make()
    }

    @objc private func addFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Assistants.Folders.Message")
        panel.prompt = String(localized: "Assistants.Allow.Confirm")
        guard panel.runModal() == .OK else { return }
        do {
            try folders.add(panel.urls)
        } catch {
            warn(String(localized: "Assistants.Folders.Failed"), error.localizedDescription)
        }
    }

    @objc private func removeFolder(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { folders.remove(path) }
    }

    private func confirm(
        _ title: String.LocalizationValue, _ message: String.LocalizationValue, button: String.LocalizationValue
    ) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: title)
        alert.informativeText = String(localized: message)
        alert.addButton(withTitle: String(localized: button))
        alert.addButton(withTitle: String(localized: "Common.Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func warn(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static let instructions = """
        Montage is a video editor. These tools edit the projects open in it, and the user sees each change as it's made.
        Start with get_project, which lists the media, tracks and clips with their IDs. Times are in seconds, and land on the nearest frame. \
        Later video tracks are drawn over earlier ones.
        Look before you cut: view_media shows frames of the source, and view_timeline the finished picture, so check your edits with it.
        Each editing call is one undo step, and either makes all of its changes or none. Prefer one call with many clips to many calls.
        Files can only be read from and written to the folders the user has allowed, which list_folder shows.
        """
}

enum MCPToken {
    private static var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "com.tsubuzaki.Montage.mcp", kSecAttrAccount: "token",
            kSecUseDataProtectionKeychain: true,
        ]
    }

    static func load() -> String? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// A new token, in place of any there was. One the keychain won't keep lasts until the app quits.
    static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        let token = (0..<4).map { _ in
            let digits = String(generator.next(), radix: 16)
            return String(repeating: "0", count: 16 - digits.count) + digits
        }.joined()
        SecItemDelete(query as CFDictionary)
        let item: [CFString: Any] = [
            kSecValueData: Data(token.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(query.merging(item) { $1 } as CFDictionary, nil)
        return token
    }
}
