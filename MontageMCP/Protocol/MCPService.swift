import Foundation

/// The Model Context Protocol over HTTP, without sessions: every request stands alone.
/// Clients from before 2026-07-28 open with `initialize`; later ones describe themselves in each request.
struct MCPService: Sendable {
    static let modernVersions = ["2026-07-28"]
    static let legacyVersions = ["2025-11-25", "2025-06-18"]
    static let path = "/mcp"

    var name: String
    var version: String
    var instructions: String
    var token: String
    var tools: [Tool]
    var isReadOnly: @Sendable () async -> Bool

    private struct Failure: Error {
        var status = 200
        var code: Int
        var message: String
        var data: JSON = .null
    }

    private static let versionKey = "io.modelcontextprotocol/protocolVersion"

    func respond(to request: HTTPRequest) async -> HTTPResponse {
        guard request.path == Self.path else { return HTTPResponse(status: 404) }
        // A web page can reach this port too, but says where it's from.
        if let origin = request.headers["origin"], !Self.isLocal(origin) { return HTTPResponse(status: 403) }
        guard isAuthorized(request) else { return HTTPResponse(status: 401, headers: ["WWW-Authenticate": "Bearer"]) }
        guard request.method == "POST" else { return HTTPResponse(status: 405, headers: ["Allow": "POST"]) }

        guard let message = try? JSON(data: request.body) else {
            return error(Failure(status: 400, code: -32700, message: "The body isn't JSON."), id: .null)
        }
        guard message["jsonrpc"] == "2.0", let method = message["method"].string else {
            return error(Failure(status: 400, code: -32600, message: "The body isn't a JSON-RPC request."), id: .null)
        }
        let id = message["id"]
        if id.isNull { return HTTPResponse(status: 202) }
        guard id.string != nil || id.int != nil else {
            return error(Failure(status: 400, code: -32600, message: "The request's id isn't a string or a whole number."), id: .null)
        }
        do {
            let isModern = try checkVersion(of: request, method: method, params: message["params"])
            var result = try await self.result(of: method, message["params"], isModern: isModern)
            if isModern {
                result = result.merging(["resultType": "complete", "_meta": ["io.modelcontextprotocol/serverInfo": serverInfo]])
            }
            return HTTPResponse(json: ["jsonrpc": "2.0", "id": id, "result": result])
        } catch let failure as Failure {
            return error(failure, id: id)
        } catch {
            return self.error(Failure(code: -32603, message: error.localizedDescription), id: id)
        }
    }

    // MARK: - Checking requests

    private static func isLocal(_ origin: String) -> Bool {
        guard let host = URLComponents(string: origin)?.host else { return false }
        return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
    }

    private func isAuthorized(_ request: HTTPRequest) -> Bool {
        let given = Array((request.headers["authorization"] ?? "").utf8)
        let expected = Array("Bearer \(token)".utf8)
        guard !token.isEmpty, given.count == expected.count else { return false }
        return zip(given, expected).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Returns whether the request describes itself, as those since 2026-07-28 do.
    private func checkVersion(of request: HTTPRequest, method: String, params: JSON) throws -> Bool {
        let header = request.headers["mcp-protocol-version"]
        guard let version = params["_meta"][Self.versionKey].string else {
            if method == "initialize" { return false }
            guard let header else { return false }
            if Self.modernVersions.contains(header) {
                throw Failure(status: 400, code: -32020, message: "MCP-Protocol-Version doesn't match _meta, which has no protocol version.")
            }
            guard Self.legacyVersions.contains(header) else { throw unsupported(header) }
            return false
        }
        guard header == version else {
            throw Failure(status: 400, code: -32020, message: "MCP-Protocol-Version doesn't match the protocol version in _meta.")
        }
        guard Self.modernVersions.contains(version) else { throw unsupported(version) }
        guard request.headers["mcp-method"] == method else {
            throw Failure(status: 400, code: -32020, message: "Mcp-Method doesn't match the request's method.")
        }
        if method == "tools/call", let name = params["name"].string, Self.decoded(request.headers["mcp-name"]) != name {
            throw Failure(status: 400, code: -32020, message: "Mcp-Name doesn't match the tool's name.")
        }
        return true
    }

    private static func decoded(_ header: String?) -> String? {
        guard let header, header.hasPrefix("=?base64?"), header.hasSuffix("?=") else { return header }
        return Data(base64Encoded: String(header.dropFirst(9).dropLast(2))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func unsupported(_ version: String) -> Failure {
        Failure(status: 400, code: -32022, message: "Unsupported protocol version", data: [
            "supported": .array((Self.modernVersions + Self.legacyVersions).map(JSON.string)), "requested": .string(version),
        ])
    }

    // MARK: - Methods

    private var serverInfo: JSON { ["name": .string(name), "title": .string(name), "version": .string(version)] }

    private func result(of method: String, _ params: JSON, isModern: Bool) async throws -> JSON {
        let caching: [String: JSON] = isModern ? ["ttlMs": 300_000, "cacheScope": "private"] : [:]
        switch method {
        case "initialize" where !isModern:
            let asked = params["protocolVersion"].string ?? ""
            return [
                "protocolVersion": .string(Self.legacyVersions.contains(asked) ? asked : Self.legacyVersions[0]),
                "capabilities": ["tools": [:]], "serverInfo": serverInfo, "instructions": .string(instructions),
            ]
        case "ping" where !isModern:
            return [:]
        case "server/discover" where isModern:
            return JSON.object(caching).merging([
                "supportedVersions": .array((Self.modernVersions + Self.legacyVersions).map(JSON.string)),
                "capabilities": ["tools": [:]], "instructions": .string(instructions),
            ])
        case "tools/list":
            return JSON.object(caching).merging(["tools": .array(tools.map(\.definition.json))])
        case "tools/call":
            guard let name = params["name"].string, let tool = tools.first(where: { $0.definition.name == name }) else {
                throw Failure(code: -32602, message: "Unknown tool: \(params["name"].string ?? "none given")")
            }
            return await call(tool, params["arguments"].isNull ? [:] : params["arguments"])
        default:
            throw Failure(status: isModern ? 404 : 200, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func call(_ tool: Tool, _ arguments: JSON) async -> JSON {
        do {
            try Schema.check(arguments, against: tool.definition.input)
            if tool.definition.access != .read, await isReadOnly() {
                throw ToolError("The server is read-only. The user can change that in \(name) with Tools > AI Assistants > Read-Only.")
            }
            return ["content": .array(try await tool.run(arguments).map(\.json))]
        } catch {
            return ["content": [ToolContent.text(error.localizedDescription).json], "isError": true]
        }
    }

    private func error(_ failure: Failure, id: JSON) -> HTTPResponse {
        var error: JSON = ["code": .number(Double(failure.code)), "message": .string(failure.message)]
        if !failure.data.isNull { error = error.merging(["data": failure.data]) }
        var body: JSON = ["jsonrpc": "2.0", "error": error]
        if !id.isNull { body = body.merging(["id": id]) }
        return HTTPResponse(status: failure.status, json: body)
    }
}
