import Foundation
import PercolatorProtocol

/// A Model Context Protocol server over newline-delimited JSON-RPC (the stdio transport): `initialize`, `ping`,
/// `tools/list`, `tools/call`; notifications are accepted and ignored. Requests run concurrently (up to
/// `maxInFlight`); each answer is one line handed to `output` (without its newline). Never throws, never exits: a bad
/// line is a JSON-RPC error, a failing tool an `isError` result.
public struct MCPServer: Sendable {
    /// Newest first: an unknown version asked for is answered with the first (the client decides whether to go on).
    public static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static let serverName = "percolator"
    public static let serverVersion = "1.0.0"
    /// Requests handled at once; reading pauses while this many are running.
    public static let maxInFlight = 16

    let registry: ToolRegistry
    let context: any ToolContext

    public init(registry: ToolRegistry, context: any ToolContext) {
        self.registry = registry
        self.context = context
    }

    /// Serves until `input` ends, then returns once every request read has been answered.
    public func run(input: AsyncStream<Data>, output: @escaping @Sendable (Data) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            for await line in input {
                if running >= Self.maxInFlight {
                    await group.next()
                    running -= 1
                }
                running += 1
                group.addTask {
                    if let answer = await handle(line) { await output(answer) }
                }
            }
        }
    }

    /// The answer to one line, or nil when it gets none (a notification, a blank line).
    func handle(_ line: Data) async -> Data? {
        switch JSONRPC.parse(line) {
        case .ignored:
            return nil
        case .failure(let id, let code, let message):
            return JSONRPC.error(id: id, code: code, message: message)
        case .message(let message):
            guard let id = message.id else { return nil }
            switch await answer(message) {
            case .success(let result): return JSONRPC.response(id: id, result: result)
            case .failure(let error): return JSONRPC.error(id: id, code: error.code, message: error.message)
            }
        }
    }

    struct RPCError: Error {
        let code: Int
        let message: String
    }

    private func answer(_ message: JSONRPC.Message) async -> Result<JSONValue, RPCError> {
        switch message.method {
        case "initialize":
            return .success(initialize(message.params))
        case "ping":
            return .success(.object([:]))
        case "tools/list":
            return .success(registry.listJSON)
        case "tools/call":
            return await callTool(message.params)
        default:
            return .failure(RPCError(code: JSONRPC.methodNotFound, message: "Method not found: \(message.method)"))
        }
    }

    private func initialize(_ params: JSONValue?) -> JSONValue {
        let asked = params?["protocolVersion"]?.stringValue
        let version = asked.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil } ?? Self.supportedProtocolVersions[0]
        return .object([
            "protocolVersion": .string(version),
            "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
            "serverInfo": .object(["name": .string(Self.serverName), "version": .string(Self.serverVersion)]),
        ])
    }

    private func callTool(_ params: JSONValue?) async -> Result<JSONValue, RPCError> {
        guard let name = params?["name"]?.stringValue else {
            return .failure(RPCError(code: JSONRPC.invalidParams, message: "tools/call needs a tool name"))
        }
        guard let tool = registry.tool(named: name) else {
            return .failure(RPCError(code: JSONRPC.invalidParams, message: "Unknown tool: \(name)"))
        }
        let arguments = params?["arguments"] ?? .object([:])
        return .success(await tool.call(arguments, context: context).json)
    }
}
