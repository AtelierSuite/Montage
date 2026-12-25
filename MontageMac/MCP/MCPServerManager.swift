import Foundation
import Network
import Observation

/// Runs the MCP server AI agents on this Mac connect to, as set in Settings.
@MainActor
@Observable
final class MCPServerManager {
    static let shared = MCPServerManager()

    private static let port: UInt16 = 48129
    private static let enabledKey = "MCPServerEnabled"
    private static let readOnlyKey = "MCPServerReadOnly"

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            update()
        }
    }

    var isReadOnly: Bool {
        didSet { UserDefaults.standard.set(isReadOnly, forKey: Self.readOnlyKey) }
    }

    let folders = MCPFolders()
    private(set) var isRunning = false
    private(set) var lastError: String?
    private var token = ""

    @ObservationIgnored private var listener: LoopbackHTTPListener?
    @ObservationIgnored private var service: MCPService?
    /// Tells one run of the server from the next, so a late failure of an old one is ignored.
    @ObservationIgnored private var run: UUID?
    @ObservationIgnored private var transition: Task<Void, Never>?

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        isReadOnly = UserDefaults.standard.bool(forKey: Self.readOnlyKey)
    }

    var endpoint: String { "http://127.0.0.1:\(Self.port)\(MCPService.path)" }

    /// The entry clients such as Claude Code and Cursor take in their list of servers.
    var clientConfiguration: String {
        let server: [String: Any] = ["type": "http", "url": endpoint, "headers": ["Authorization": "Bearer \(token)"]]
        let data = try? JSONSerialization.data(
            withJSONObject: ["mcpServers": ["montage": server]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        return String(decoding: data ?? Data(), as: UTF8.self)
    }

    // MARK: - Running

    func startIfEnabled() {
        if isEnabled { update() }
    }

    /// Starts or stops the server to match the setting, one change after another, so turning it off and on again finds the port free.
    private func update() {
        enqueue { [self] in
            if isEnabled { await start() } else { await stop() }
        }
    }

    private func enqueue(_ change: @escaping @MainActor () async -> Void) {
        let previous = transition
        transition = Task {
            await previous?.value
            await change()
        }
    }

    private func start() async {
        guard run == nil else { return }
        lastError = nil
        let run = UUID()
        self.run = run
        do {
            if token.isEmpty { token = try MCPTokenKeychain.load() ?? "" }
            if token.isEmpty { token = try Self.makeToken() }
            let service = try await MCPService(
                name: "Montage", version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                instructions: Self.instructions, port: Self.port, tools: AppTools(folders: folders).all,
                token: { [weak self] in await self?.acceptedToken ?? "" }, isReadOnly: { [weak self] in await self?.isReadOnly ?? true }
            )
            self.service = service
            let listener = try LoopbackHTTPListener(port: Self.port) { [weak self] error in
                Task { @MainActor in self?.enqueue { await self?.fail(error, in: run) } }
            } handler: { request in
                // Kept from napping while it works, as it's usually behind the agent's own app.
                let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "MCP")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                return await service.respond(to: request)
            }
            self.listener = listener
            try await listener.start()
            isRunning = true
        } catch {
            await fail(error, in: run)
        }
    }

    private func stop() async {
        lastError = nil
        await tearDown()
    }

    private func fail(_ error: any Error, in run: UUID) async {
        guard self.run == run else { return }
        if let error = error as? NWError, case .posix(.EADDRINUSE) = error {
            lastError = String(format: String(localized: "Settings.MCP.PortInUse"), String(Self.port))
        } else {
            lastError = error.localizedDescription
        }
        await tearDown()
    }

    /// Returns once the port has been let go.
    private func tearDown() async {
        let (listener, service) = (listener, service)
        (self.listener, self.service, run) = (nil, nil, nil)
        isRunning = false
        await listener?.stop()
        await service?.stop()
    }

    /// Asked for with each request, so a new token shuts out old clients at once, as does turning the server off.
    private var acceptedToken: String { isEnabled ? token : "" }

    // MARK: - Token

    func regenerateToken() {
        do {
            token = try Self.makeToken()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func makeToken() throws -> String {
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        try MCPTokenKeychain.save(token)
        return token
    }

    // MARK: - Folders

    func addFolder(_ url: URL) {
        do {
            try folders.add(url)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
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
