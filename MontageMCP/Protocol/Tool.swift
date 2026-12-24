import Foundation

struct ToolDefinition: Sendable {
    enum Access: Sendable {
        case read, edit, destructive
    }

    var name: String
    var title: String
    var description: String
    var access: Access
    var input: JSON

    init(_ name: String, _ title: String, _ access: Access, _ description: String, _ input: JSON = Schema.object([:])) {
        self.name = name
        self.title = title
        self.access = access
        self.description = description
        self.input = input
    }

    func adding(_ properties: [String: JSON]) -> ToolDefinition {
        var definition = self
        definition.input = input.merging(["properties": input["properties"].merging(properties)])
        return definition
    }
}

struct Tool: Sendable {
    var definition: ToolDefinition
    var run: @Sendable (JSON) async throws -> [ToolContent]
}

enum ToolContent: Equatable, Sendable {
    case text(String)
    case image(Data, mimeType: String)

    static func json(_ value: JSON) -> ToolContent { .text(value.text) }
}

/// Why a tool did nothing, in words for the agent to act on.
struct ToolError: LocalizedError, Equatable {
    var message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }

    static func readOnly(in app: String) -> ToolError {
        ToolError("The server is read-only. The user can change that in \(app) > Settings > MCP.")
    }
}
