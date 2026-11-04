import Foundation
import PercolatorProtocol

/// percolator-mcp's configuration, from the environment the agent's MCP server entry sets.
public enum MCPLaunch {
    public static let socketVariable = "PERCOLATOR_MCP_SOCKET"
    public static let tokenVariable = "PERCOLATOR_MCP_TOKEN"
    /// The session id, wire form `host:local`.
    public static let sessionVariable = "PERCOLATOR_MCP_SESSION"

    /// A `DaemonSession` for a complete environment. Otherwise the problem is logged once and every tool call fails
    /// with it, so the agent sees why rather than a server that won't start.
    public static func context(environment: [String: String], log: (String) -> Void = { _ in }) -> any ToolContext {
        let missing = [socketVariable, tokenVariable, sessionVariable].filter { (environment[$0] ?? "").isEmpty }
        let problem: String
        if !missing.isEmpty {
            problem = "Percolator browser tools aren't configured: \(missing.joined(separator: ", ")) not set"
        } else if let socket = environment[socketVariable], let token = environment[tokenVariable],
                  let session = environment[sessionVariable].flatMap(SessionID.init(string:)) {
            return DaemonSession(socket: URL(fileURLWithPath: socket), token: token, sessionID: session)
        } else {
            problem = "Percolator browser tools aren't configured: \(sessionVariable) is not a session id"
        }
        log(problem)
        return UnavailableContext(message: problem)
    }
}

/// A context whose every call fails with `message`.
struct UnavailableContext: ToolContext {
    let message: String

    func openBrowser(url: String, region: LayoutRegion?) async throws -> BrowserTab { throw ToolError(message) }
    func browserTabs() async throws -> [BrowserTab] { throw ToolError(message) }
    func closeBrowser(tab: BrowserTabID) async throws { throw ToolError(message) }
}
