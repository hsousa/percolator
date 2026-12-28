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
    /// How work lands in the session's project (`MCPLaunch.landingVariable`), before the instructions every session gets.
    let landing: String?

    public init(registry: ToolRegistry, context: any ToolContext, landing: String? = nil) {
        self.landing = landing.flatMap { $0.isEmpty ? nil : $0 }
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
            "instructions": .string([landing, Self.instructions].compactMap(\.self).joined(separator: "\n\n")),
        ])
    }

    /// `InitializeResult.instructions` (#67, ADR 0001): workspace etiquette for every client that reads it (Claude
    /// Code puts it in the system prompt). The launch hint (`McpServerLaunch.toolsHint`) names the tools and doesn't
    /// repeat this.
    public static let instructions = """
        These tools reach only the Percolator session you run in: its tabs, regions and terminals, never another \
        session's. When the person should look at something you opened or changed (a diff, a page, a terminal, a \
        simulator), reveal it (the open tools do by default; workspace_reveal otherwise): that selects the tab without \
        taking their keyboard focus. Don't close, move or resize tabs the person is using without a reason, and never \
        close a terminal that runs something they need. Agent and tasks tabs can't be closed or moved. \
        workspace_layout lists the tabs with the references the other tools take. \
        To show the person a file (a document, PDF or picture you wrote, in the workspace or outside it), open it with \
        workspace_open kind file and its path; an HTML page shows there as source, so open it rendered with \
        browser_open with its path. To show a picture inline in your reply, write ![caption](path) with its \
        absolute or workspace-relative path, in angle brackets when it has spaces: ![caption](<path>). \
        A folder of long-running output (a test, VM or perf run still writing) holding a `.running` file whose first \
        line is its pid is never pruned while that process lives. After a heavy run left big output, disk_usage shows \
        what is disposable and disk_prune deletes it from this session's checkout; never prune as a \
        routine step.
        """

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
