import Foundation
import Testing

struct MCPServiceTests {
    private static let modern = "2026-07-28"

    private func service(token: String = "secret", isReadOnly: Bool = false) async throws -> MCPService {
        try await MCPService(
            name: "Montage", version: "1", instructions: "Edit videos.", port: 48129,
            tools: [
                Tool(definition: ToolDefinition("echo", "Echo", .read, "Says it back", Schema.object(["say": Schema.string()]))) { [.json($0)] },
                Tool(definition: ToolDefinition("fail", "Fail", .edit, "Never works")) { _ in throw ToolError("It broke.") },
                Tool(definition: ToolDefinition("draw", "Draw", .edit, "Makes a picture")) { _ in [.image(Data([1, 2]), mimeType: "image/jpeg")] },
            ],
            token: { token }, isReadOnly: { isReadOnly }
        )
    }

    private func request(_ body: JSON, headers: [String: String] = [:]) -> LoopbackRequest {
        let all = [
            "host": "127.0.0.1:48129", "authorization": "Bearer secret", "content-type": "application/json",
            "accept": "application/json, text/event-stream",
        ].merging(headers) { $1 }
        return LoopbackRequest(method: "POST", path: "/mcp", headers: all.map { .init(name: $0.key, value: $0.value) }, body: body.data)
    }

    private func legacy(_ method: String, _ params: JSON = [:], headers: [String: String] = [:]) -> LoopbackRequest {
        request(
            ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": params],
            headers: ["mcp-protocol-version": "2025-11-25"].merging(headers) { $1 }
        )
    }

    private func current(_ method: String, _ params: JSON = [:], version: String = modern, headers: [String: String] = [:]) -> LoopbackRequest {
        let params = params.merging(["_meta": [
            "io.modelcontextprotocol/protocolVersion": .string(version), "io.modelcontextprotocol/clientCapabilities": [:],
        ]])
        var all = ["mcp-protocol-version": version, "mcp-method": method]
        if let name = params["name"].string { all["mcp-name"] = name }
        return request(["jsonrpc": "2.0", "id": "a", "method": .string(method), "params": params], headers: all.merging(headers) { $1 })
    }

    private func answer(_ request: LoopbackRequest, isReadOnly: Bool = false) async throws -> (status: Int, body: JSON) {
        let service = try await service(isReadOnly: isReadOnly)
        let response = await service.respond(to: request)
        var body = Data()
        switch response.body {
        case .data(let data): body = data
        case .stream(let parts): for try await part in parts { body += part }
        }
        await service.stop()
        return (response.status, body.isEmpty ? .null : try JSON(data: body))
    }

    // MARK: - Getting in

    @Test func turnsAwayWhoeverHasNoToken() async throws {
        for authorization in ["", "secret", "Bearer secreT", "Bearer secret2", "Bearer "] {
            #expect(try await answer(legacy("ping", headers: ["authorization": authorization])).status == 401)
        }
        let open = try await service(token: "")
        #expect(await open.respond(to: legacy("ping", headers: ["authorization": "Bearer "])).status == 401)
        await open.stop()
    }

    @Test func turnsAwayWebPages() async throws {
        for (origin, status) in [
            ("https://example.com", 403), ("null", 403), ("http://localhost.example.com", 403),
            ("http://localhost:6274", 200), ("http://127.0.0.1", 200),
        ] {
            #expect(try await answer(legacy("ping", headers: ["origin": origin])).status == status, "\(origin)")
        }
        #expect(try await answer(legacy("ping", headers: ["host": "example.com:48129"])).status == 421)
    }

    @Test func answersOnlyPostsToItsPath() async throws {
        var get = legacy("ping")
        get.method = "GET"
        #expect(try await answer(get).status == 405)
        var elsewhere = legacy("ping")
        elsewhere.path = "/"
        #expect(try await answer(elsewhere).status == 404)
    }

    @Test func refusesWhatIsNotARequest() async throws {
        var garbage = legacy("ping")
        garbage.body = Data("{".utf8)
        let unreadable = try await answer(garbage)
        #expect(unreadable.status == 400)
        #expect(unreadable.body["error"]["code"] == -32700)
    }

    // MARK: - Clients that initialize

    @Test func initializesWithTheVersionAskedFor() async throws {
        for (asked, given) in [("2025-06-18", "2025-06-18"), ("2025-11-25", "2025-11-25"), ("1999-01-01", "2025-11-25")] {
            let body = try await answer(request([
                "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": .string(asked)],
            ])).body
            #expect(body["id"] == 1)
            #expect(body["result"]["protocolVersion"] == .string(given))
            #expect(body["result"]["serverInfo"]["name"] == "Montage")
            #expect(body["result"]["capabilities"] == ["tools": [:]])
        }
        let initialized = try await answer(request(["jsonrpc": "2.0", "method": "notifications/initialized"]))
        #expect(initialized.status == 202)
        #expect(initialized.body.isNull)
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

    @MainActor
    private final class Busy {
        var isReadOnly = false
        var tries = 0
        var whileBusy: () -> Void = {}

        /// Finds the user's undo step open the first few times.
        func edit(after busyTries: Int) throws -> [ToolContent] {
            tries += 1
            guard tries > busyTries else {
                whileBusy()
                throw StepUnfinished()
            }
            return [.text("Done")]
        }
    }

    private func edit(_ busy: Busy, after busyTries: Int, patience: Duration = .seconds(30)) async throws -> JSON {
        let service = try await MCPService(
            name: "Montage", version: "1", instructions: "", port: 48129,
            tools: [Tool(definition: ToolDefinition("edit", "Edit", .edit, "Edits")) { _ in try await busy.edit(after: busyTries) }],
            patience: patience, token: { "secret" }, isReadOnly: { await busy.isReadOnly }
        )
        let response = await service.respond(to: legacy("tools/call", ["name": "edit"]))
        await service.stop()
        guard case .data(let body) = response.body else { return .null }
        return try JSON(data: body)["result"]
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func startsOverOnceTheUsersStepIsFinished() async throws {
        let busy = Busy()
        #expect(try await edit(busy, after: 2) == ["content": [["type": "text", "text": "Done"]]])
        #expect(busy.tries == 3)

        let turnedReadOnly = Busy()
        turnedReadOnly.whileBusy = { [unowned turnedReadOnly] in turnedReadOnly.isReadOnly = true }
        #expect(try await edit(turnedReadOnly, after: 1)["isError"] == true)
        #expect(turnedReadOnly.tries == 1)
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func givesUpOnAStepThatStaysOpen() async throws {
        #expect(try await edit(Busy(), after: .max, patience: .milliseconds(30))["isError"] == true)

        let cancelled = Busy()
        let call = Task { try await StepUnfinished.retrying(for: .seconds(30)) { try cancelled.edit(after: 1) } }
        cancelled.whileBusy = { call.cancel() }
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(cancelled.tries == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aSlowToolHoldsUpNoOther() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let service = try await MCPService(
            name: "Montage", version: "1", instructions: "", port: 48129,
            tools: [
                Tool(definition: ToolDefinition("wait", "Wait", .read, "Waits")) { _ in
                    for await _ in gate { break }
                    return []
                },
                Tool(definition: ToolDefinition("open", "Open", .read, "Lets go")) { _ in
                    open.yield()
                    return []
                },
            ],
            token: { "secret" }, isReadOnly: { false }
        )
        async let waited = service.respond(to: legacy("tools/call", ["name": "wait"]))
        let opened = await service.respond(to: legacy("tools/call", ["name": "open"]))
        #expect(opened.status == 200)
        #expect(await waited.status == 200)
        await service.stop()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func cancelsAToolNobodyWaitsFor(isModern: Bool) async throws {
        let (events, event) = AsyncStream<String>.makeStream()
        let service = try await MCPService(
            name: "Montage", version: "1", instructions: "", port: 48129,
            tools: [Tool(definition: ToolDefinition("wait", "Wait", .read, "Waits")) { _ in
                event.yield("began")
                do { try await Task.sleep(for: .seconds(50)) } catch { event.yield("cancelled") }
                return []
            }],
            token: { "secret" }, isReadOnly: { false }
        )
        let params: JSON = ["name": "wait"]
        let request = isModern ? current("tools/call", params) : legacy("tools/call", params)
        let call = Task { await service.respond(to: request) }
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == "began")
        call.cancel()
        #expect(await iterator.next() == "cancelled")
        _ = await call.value
        await service.stop()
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
        #expect(refused.body["error"]["data"]["supported"].strings.prefix(3) == ["2026-07-28", "2025-11-25", "2025-06-18"])
        let gone = try await answer(current("initialize"))
        #expect(gone.status == 404)
        #expect(gone.body["error"]["code"] == -32601)
    }

    // MARK: - Over the network

    @Test func servesSeveralClientsOverLoopback() async throws {
        let service = try await service()
        let listener = try LoopbackHTTPListener(port: 0) { request in
            // The port is only known once it's listening.
            var request = request
            request.headers.removeAll { $0.name == "Host" }
            request.headers.append(.init(name: "Host", value: "127.0.0.1:48129"))
            return await service.respond(to: request)
        }
        try await listener.start()
        let port = try #require(listener.port)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for client in 0..<8 {
                group.addTask {
                    // Every client uses the same id, as clients do.
                    let long = String(repeating: "あ\(client)", count: 50_000)
                    let sent = self.legacy("tools/call", ["name": "echo", "arguments": ["say": .string(long)]])
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    for header in sent.headers where header.name != "host" { request.setValue(header.value, forHTTPHeaderField: header.name) }
                    request.httpBody = sent.body
                    let (data, response) = try await URLSession.shared.data(for: request)
                    #expect((response as? HTTPURLResponse)?.statusCode == 200)
                    let text = try JSON(data: data)["result"]["content"].array?.first?["text"].string ?? ""
                    #expect(try JSON(data: Data(text.utf8))["say"].string == long)
                }
            }
            try await group.waitForAll()
        }
        await listener.stop()
        await service.stop()
    }
}
