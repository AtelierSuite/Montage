import Foundation
import Network
import Testing

struct MCPServiceTests {
    private static let modern = "2026-07-28"

    private func service(isReadOnly: Bool = false) -> MCPService {
        MCPService(
            name: "Montage", version: "1", instructions: "Edit videos.", token: "secret",
            tools: [
                Tool(definition: ToolDefinition("echo", "Echo", .read, "Says it back", Schema.object(["say": Schema.string()]))) { [.json($0)] },
                Tool(definition: ToolDefinition("fail", "Fail", .edit, "Never works")) { _ in throw ToolError("It broke.") },
                Tool(definition: ToolDefinition("draw", "Draw", .edit, "Makes a picture")) { _ in [.image(Data([1, 2]), mimeType: "image/jpeg")] },
            ],
            isReadOnly: { isReadOnly }
        )
    }

    private func request(_ body: JSON, headers: [String: String] = [:]) -> HTTPRequest {
        HTTPRequest(method: "POST", path: "/mcp", headers: ["authorization": "Bearer secret"].merging(headers) { $1 }, body: body.data)
    }

    private func legacy(_ method: String, _ params: JSON = [:]) -> HTTPRequest {
        request(["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": params], headers: ["mcp-protocol-version": "2025-11-25"])
    }

    private func current(_ method: String, _ params: JSON = [:], version: String = modern, headers: [String: String] = [:]) -> HTTPRequest {
        let params = params.merging(["_meta": ["io.modelcontextprotocol/protocolVersion": .string(version)]])
        var all = ["mcp-protocol-version": version, "mcp-method": method]
        if let name = params["name"].string { all["mcp-name"] = name }
        return request(["jsonrpc": "2.0", "id": "a", "method": .string(method), "params": params], headers: all.merging(headers) { $1 })
    }

    private func answer(_ request: HTTPRequest, isReadOnly: Bool = false) async throws -> (status: Int, body: JSON) {
        let response = await service(isReadOnly: isReadOnly).respond(to: request)
        return (response.status, try JSON(data: response.body))
    }

    // MARK: - Getting in

    @Test func turnsAwayWhoeverHasNoToken() async {
        for authorization in ["", "secret", "Bearer secreT", "Bearer secret2", "Bearer "] {
            var request = legacy("ping")
            request.headers["authorization"] = authorization
            #expect(await service().respond(to: request).status == 401)
        }
        var open = service()
        open.token = ""
        var request = legacy("ping")
        request.headers["authorization"] = "Bearer "
        #expect(await open.respond(to: request).status == 401)
    }

    @Test func turnsAwayWebPages() async {
        for (origin, status) in [
            ("https://example.com", 403), ("null", 403), ("http://localhost.example.com", 403),
            ("http://localhost:6274", 200), ("http://127.0.0.1", 200),
        ] {
            var request = legacy("ping")
            request.headers["origin"] = origin
            #expect(await service().respond(to: request).status == status, "\(origin)")
        }
    }

    @Test func answersOnlyPostsToItsPath() async {
        var get = legacy("ping")
        get.method = "GET"
        #expect(await service().respond(to: get).status == 405)
        var elsewhere = legacy("ping")
        elsewhere.path = "/"
        #expect(await service().respond(to: elsewhere).status == 404)
    }

    @Test func refusesWhatIsNotARequest() async throws {
        var garbage = legacy("ping")
        garbage.body = Data("{".utf8)
        let unreadable = try await answer(garbage)
        #expect(unreadable.status == 400)
        #expect(unreadable.body["error"]["code"] == -32700)
        #expect(try await answer(request([["jsonrpc": "2.0"]])).body["error"]["code"] == -32600)
        #expect(try await answer(request(["jsonrpc": "2.0", "id": 1.5, "method": "ping"])).body["error"]["code"] == -32600)
    }

    // MARK: - Clients that initialize

    @Test func initializesWithTheVersionAskedFor() async throws {
        for (asked, given) in [("2025-06-18", "2025-06-18"), ("2025-11-25", "2025-11-25"), ("2024-11-05", "2025-11-25")] {
            let body = try await answer(request([
                "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": .string(asked)],
            ])).body
            #expect(body["id"] == 1)
            #expect(body["result"]["protocolVersion"] == .string(given))
            #expect(body["result"]["serverInfo"]["name"] == "Montage")
            #expect(body["result"]["capabilities"] == ["tools": [:]])
        }
        let initialized = await service().respond(to: request(["jsonrpc": "2.0", "method": "notifications/initialized"]))
        #expect(initialized.status == 202)
        #expect(initialized.body.isEmpty)
    }

    @Test func listsAndCallsTools() async throws {
        let list = try await answer(legacy("tools/list")).body["result"]
        #expect(list["tools"].array?.map { $0["name"] } == ["echo", "fail", "draw"])
        #expect(list["tools"].array?.first?["annotations"]["readOnlyHint"] == true)
        #expect(list["resultType"].isNull)

        let echoed = try await answer(legacy("tools/call", ["name": "echo", "arguments": ["say": "hi"]])).body["result"]
        #expect(echoed == ["content": [["type": "text", "text": #"{"say":"hi"}"#]]])
        let drawn = try await answer(legacy("tools/call", ["name": "draw"])).body["result"]
        #expect(drawn == ["content": [["type": "image", "data": "AQI=", "mimeType": "image/jpeg"]]])
    }

    @Test func tellsTheAgentWhatWentWrong() async throws {
        let failed = try await answer(legacy("tools/call", ["name": "fail"])).body["result"]
        #expect(failed == ["content": [["type": "text", "text": "It broke."]], "isError": true])
        let mistaken = try await answer(legacy("tools/call", ["name": "echo", "arguments": ["say": 1]])).body["result"]
        #expect(mistaken["isError"] == true)
        #expect(try await answer(legacy("tools/call", ["name": "none"])).body["error"]["code"] == -32602)
        let unknown = try await answer(legacy("resources/list"))
        #expect(unknown.status == 200)
        #expect(unknown.body["error"]["code"] == -32601)
    }

    @Test func readsButDoesNotEditWhenReadOnly() async throws {
        let read = try await answer(legacy("tools/call", ["name": "echo"]), isReadOnly: true).body["result"]
        #expect(read["isError"].isNull)
        let edit = try await answer(legacy("tools/call", ["name": "draw"]), isReadOnly: true).body["result"]
        #expect(edit["isError"] == true)
    }

    // MARK: - Clients that describe each request

    @Test func answersRequestsThatStandAlone() async throws {
        let discovered = try await answer(current("server/discover")).body["result"]
        #expect(discovered["supportedVersions"].strings.first == Self.modern)
        #expect(discovered["resultType"] == "complete")
        #expect(discovered["cacheScope"] == "private")
        #expect(discovered["ttlMs"].int != nil)
        #expect(discovered["_meta"]["io.modelcontextprotocol/serverInfo"]["name"] == "Montage")

        let called = try await answer(current("tools/call", ["name": "echo", "arguments": ["say": "hi"]])).body
        #expect(called["id"] == "a")
        #expect(called["result"]["resultType"] == "complete")
        let encoded = current("tools/call", ["name": "echo"], headers: ["mcp-name": "=?base64?ZWNobw==?="])
        #expect(try await answer(encoded).status == 200)
    }

    @Test func refusesHeadersThatDisagree() async throws {
        for headers in [["mcp-protocol-version": "2025-11-25"], ["mcp-method": "tools/list"], ["mcp-name": "fail"]] {
            let refused = try await answer(current("tools/call", ["name": "echo"], headers: headers))
            #expect(refused.status == 400)
            #expect(refused.body["error"]["code"] == -32020)
        }
    }

    @Test func namesTheVersionsItKnows() async throws {
        let refused = try await answer(current("tools/list", version: "2030-01-01"))
        #expect(refused.status == 400)
        #expect(refused.body["error"]["code"] == -32022)
        #expect(refused.body["error"]["data"]["requested"] == "2030-01-01")
        #expect(refused.body["error"]["data"]["supported"].strings == ["2026-07-28", "2025-11-25", "2025-06-18"])
        let gone = try await answer(current("initialize"))
        #expect(gone.status == 404)
        #expect(gone.body["error"]["code"] == -32601)
    }

    // MARK: - Over the network

    @Test func servesOverLoopback() async throws {
        let service = service()
        let server = try HTTPServer(port: UInt16.random(in: 49_152...65_000)) { await service.respond(to: $0) }
        defer { server.stop() }
        try await start(server)
        let port = try #require(server.port)
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/mcp")))
        request.httpMethod = "POST"
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let long = String(repeating: "あ", count: 300_000)
        request.httpBody = (["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "echo", "arguments": ["say": .string(long)]]] as JSON).data
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let text = try JSON(data: data)["result"]["content"].array?.first?["text"].string ?? ""
        #expect(try JSON(data: Data(text.utf8))["say"].string == long)
    }

    @Test func onlyOneServerCanHaveAPort() async throws {
        let port = UInt16.random(in: 49_152...65_000)
        let first = try HTTPServer(port: port) { _ in HTTPResponse(status: 404) }
        defer { first.stop() }
        try await start(first)
        await #expect(throws: (any Error).self) {
            let second = try HTTPServer(port: port) { _ in HTTPResponse(status: 404) }
            defer { second.stop() }
            try await start(second)
        }
    }

    private func start(_ server: HTTPServer) async throws {
        let (states, continuation) = AsyncStream.makeStream(of: NWListener.State.self)
        server.start { continuation.yield($0) }
        for await state in states {
            switch state {
            case .ready: return
            case .failed(let error), .waiting(let error): throw error
            default: break
            }
        }
    }
}
