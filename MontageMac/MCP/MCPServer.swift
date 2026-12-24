import Foundation
import Network
import Observation
import Security

/// Lets AI agents on this Mac edit the open projects, while the user has it turned on.
@MainActor
@Observable
final class MCPServer {
    static let shared = MCPServer()

    private static let enabledKey = "MCP.Enabled"
    private static let readOnlyKey = "MCP.ReadOnly"
    private static let portKey = "MCP.Port"
    private static let defaultPort: UInt16 = 1695

    enum Status: Equatable {
        case stopped, starting, running
        case failed(String)
    }

    private(set) var status = Status.stopped
    let folders = MCPFolders()

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            restart()
        }
    }

    var isReadOnly: Bool {
        didSet { UserDefaults.standard.set(isReadOnly, forKey: Self.readOnlyKey) }
    }

    var port: UInt16 {
        didSet {
            guard port != oldValue else { return }
            UserDefaults.standard.set(Int(port), forKey: Self.portKey)
            restart()
        }
    }

    private var token: String
    @ObservationIgnored private var server: HTTPServer?
    /// Told apart from servers since replaced, whose last words can come late.
    @ObservationIgnored private var generation = 0

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        isReadOnly = defaults.bool(forKey: Self.readOnlyKey)
        port = UInt16(exactly: defaults.integer(forKey: Self.portKey)).flatMap { $0 >= 1024 ? $0 : nil } ?? Self.defaultPort
        token = MCPToken.load() ?? MCPToken.make()
    }

    var endpoint: String { "http://127.0.0.1:\(port)\(MCPService.path)" }

    /// The entry clients such as Claude Code and Cursor take in their list of servers.
    var clientConfiguration: String {
        let configuration: [String: Any] = ["mcpServers": ["montage": [
            "type": "http", "url": endpoint, "headers": ["Authorization": "Bearer \(token)"],
        ]]]
        let data = try? JSONSerialization.data(withJSONObject: configuration, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func startIfEnabled() {
        if isEnabled { restart() }
    }

    func replaceToken() {
        token = MCPToken.make()
        restart()
    }

    private func restart() {
        server?.stop()
        server = nil
        generation += 1
        guard isEnabled else {
            status = .stopped
            return
        }
        status = .starting
        let generation = generation
        let service = MCPService(
            name: "Montage", version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            instructions: Self.instructions, token: token, tools: AppTools(folders: folders).all,
            isReadOnly: { [weak self] in await self?.isReadOnly ?? true }
        )
        do {
            let server = try HTTPServer(port: port) { request in
                // Kept from napping while it works, as it's usually behind the agent's own app.
                let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "MCP")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                return await service.respond(to: request)
            }
            self.server = server
            server.start { [weak self] state in
                Task { @MainActor in self?.serverDidChange(to: state, generation: generation) }
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func serverDidChange(to state: NWListener.State, generation: Int) {
        guard generation == self.generation else { return }
        switch state {
        case .ready: status = .running
        case .failed(let error), .waiting(let error):
            status = .failed(error.localizedDescription)
            server?.stop()
            server = nil
            self.generation += 1
        default: break
        }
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
