import Foundation
import PercolatorProtocol

/// The daemon, as the tools see it: everything is scoped to the session the token was minted for.
public protocol ToolContext: Sendable {
    func openBrowser(url: String, region: LayoutRegion?) async throws -> BrowserTab
    func browserTabs() async throws -> [BrowserTab]
    func closeBrowser(tab: BrowserTabID) async throws
}

/// A failure meant for the agent: its `message` becomes the tool result's text (`isError`).
public struct ToolError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

public struct ToolResult: Sendable, Equatable {
    public let text: String
    public let isError: Bool

    public init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    /// The `tools/call` result object.
    var json: JSONValue {
        .object([
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "isError": .bool(isError),
        ])
    }

    /// Any error a handler throws, worded for the agent: a `ToolError`'s or a daemon `ProtocolError`'s message as is.
    static func failure(_ error: any Error) -> ToolResult {
        switch error {
        case let error as ToolError: ToolResult(text: error.message, isError: true)
        case let error as ProtocolError: ToolResult(text: error.message, isError: true)
        default: ToolResult(text: "Tool failed: \(error)", isError: true)
        }
    }
}

public struct ToolDefinition: Sendable {
    public let name: String
    public let description: String
    /// A JSON Schema object (`type: object`).
    public let inputSchema: JSONValue
    public let handler: @Sendable (JSONValue, any ToolContext) async throws -> ToolResult

    public init(
        name: String, description: String, inputSchema: JSONValue,
        handler: @escaping @Sendable (JSONValue, any ToolContext) async throws -> ToolResult
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.handler = handler
    }

    /// Runs the handler; a thrown error becomes an `isError` result, never a JSON-RPC error.
    func call(_ arguments: JSONValue, context: any ToolContext) async -> ToolResult {
        do {
            return try await handler(arguments, context)
        } catch {
            return ToolResult.failure(error)
        }
    }
}

public struct ToolRegistry: Sendable {
    public let tools: [ToolDefinition]

    public init(_ tools: [ToolDefinition]) {
        precondition(Set(tools.map(\.name)).count == tools.count, "tool names must be unique")
        self.tools = tools
    }

    public static func browser() -> ToolRegistry {
        ToolRegistry(BrowserTools.all)
    }

    public func tool(named name: String) -> ToolDefinition? {
        tools.first { $0.name == name }
    }

    /// The `tools/list` result object.
    var listJSON: JSONValue {
        .object(["tools": .array(tools.map { tool in
            .object([
                "name": .string(tool.name), "description": .string(tool.description), "inputSchema": tool.inputSchema,
            ])
        })])
    }
}
