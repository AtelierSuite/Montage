import Foundation
import MCP

/// The app's tools behind the MCP Swift SDK, which speaks the protocol and checks each request.
struct MCPService: Sendable {
    static let path = "/mcp"

    private let server: Server
    private let transport: StatelessHTTPServerTransport

    init(
        name: String, version: String, instructions: String, port: UInt16, tools: [Tool], patience: Duration = .seconds(2),
        token: @escaping @Sendable () async -> String, isReadOnly: @escaping @Sendable () async -> Bool
    ) async throws {
        server = Server(
            info: Implementation(name: name, version: version, title: name), instructions: instructions,
            capabilities: .init(tools: .init()),
            // Well under the listener's limit on connections, which these hold on to.
            configuration: .init(maximumSubscriptionStreams: 8)
        )
        let hosts = ["127.0.0.1", "localhost", "[::1]"]
        transport = StatelessHTTPServerTransport(validators: [
            OriginValidator(allowedHosts: hosts.map { "\($0):\(port)" }, allowedOrigins: hosts.map { "http://\($0):*" }),
            TokenValidator(token: token), AcceptHeaderValidator(mode: .requiresJSON), ContentTypeValidator(), ProtocolVersionValidator(),
        ])
        for tool in tools {
            await server.addTool(tool.definition.listing) { arguments, _ in
                do {
                    let arguments = JSON.object(arguments.mapValues(JSON.init))
                    try Schema.check(arguments, against: tool.definition.input)
                    let content = try await StepUnfinished.retrying(for: patience) {
                        if tool.definition.access != .read, await isReadOnly() { throw ToolError.readOnly(in: name) }
                        return try await tool.run(arguments)
                    }
                    return CallTool.Result(content: content.map(\.block))
                } catch {
                    return CallTool.Result(content: [.text(error.localizedDescription)], isError: true)
                }
            }
        }
        try await server.start(transport: transport)
    }

    func respond(to request: LoopbackRequest) async -> LoopbackResponse {
        guard request.path == Self.path else { return LoopbackResponse(status: 404) }
        let response = await transport.handleRequest(HTTPRequest(
            method: request.method, headerFields: request.headers.map { ($0.name, $0.value) }, body: request.body, path: request.path
        ))
        let body: LoopbackResponse.Body = switch response.body {
        case .empty: .data(Data())
        case .data(let data): .data(data)
        case .stream(let events): .stream(events)
        }
        return LoopbackResponse(status: response.statusCode, headers: response.headers, body: body)
    }

    func stop() async { await server.stop() }
}

/// The SDK's own check is for OAuth, which needs a sign-in server.
private struct TokenValidator: HTTPRequestValidator {
    let token: @Sendable () async -> String

    func validate(_ request: HTTPRequest, context: HTTPValidationContext) async -> HTTPResponse? {
        let parts = (request.value(forHeader: HTTPHeaderName.authorization) ?? "").split(separator: " ", maxSplits: 1)
        let given = parts.count == 2 && parts[0].lowercased() == "bearer" ? Array(parts[1].utf8) : []
        let expected = Array(await token().utf8)
        guard !expected.isEmpty, given.count == expected.count,
              zip(given, expected).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else {
            return .error(statusCode: 401, .invalidRequest("Unauthorized"), headers: ["WWW-Authenticate": "Bearer"])
        }
        return nil
    }
}

extension ToolDefinition {
    fileprivate var listing: MCP.Tool {
        MCP.Tool(
            name: name, description: description, inputSchema: Value(input), title: title,
            annotations: [.title(title), .readOnly(access == .read), .destructive(access == .destructive), .closedWorld]
        )
    }
}

extension ToolContent {
    fileprivate var block: ContentBlock {
        switch self {
        case .text(let text): .text(text)
        case .image(let data, let mimeType): .image(data, mimeType: mimeType)
        }
    }
}

extension JSON {
    init(_ value: MCP.Value) {
        self = switch value {
        case .null: .null
        case .bool(let value): .bool(value)
        case .int(let value): .number(Double(value))
        case .double(let value): .number(value)
        case .string(let value): .string(value)
        case .array(let items): .array(items.map(JSON.init))
        case .object(let members): .object(members.mapValues(JSON.init))
        }
    }
}

extension Value {
    init(_ json: JSON) {
        self = switch json {
        case .null: .null
        case .bool(let value): .bool(value)
        case .number(let value): value.isFinite ? Int(exactly: value).map(Value.int) ?? .double(value) : .null
        case .string(let value): .string(value)
        case .array(let items): .array(items.map { Value($0) })
        case .object(let members): .object(members.mapValues { Value($0) })
        }
    }
}
