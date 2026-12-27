import Foundation
import PercolatorProtocol

/// Claude Code's minimal mode (`--bare`, `CLAUDE_CODE_SIMPLE`), which its docs say becomes the default for `-p` (#1642): no
/// subscription login, hooks, CLAUDE.md or auto memory. An agent is never launched in it, so one that starts in it says so.
enum ClaudeBareMode {
    static let variable = "CLAUDE_CODE_SIMPLE"
    static let notice = """
        Claude Code started in bare mode, which ignores your subscription login, hooks and CLAUDE.md. Signing in again won't \
        help. Update Percolator, or go back to the Claude Code version you had before.
        """
    /// The only built-in tools bare mode has.
    private static let tools: Set<String> = ["Bash", "Edit", "Read"]

    /// Added in any mode once an MCP server has resources (Percolator's may): they say nothing.
    private static let resourceTools: Set<String> = ["ListMcpResourcesTool", "ReadMcpResourceTool", "ReadMcpResourceDirTool"]

    /// Whether an init line is a bare process's: no built-in tool but those, and no `memory_paths`. Claude has no field that
    /// says so; both together, as either alone can be a setting (denied tools, auto memory off). Never the account: signed
    /// out and API-key sessions report the same one.
    static func isBare(initLine json: JSONValue) -> Bool {
        let builtIn = (json["tools"]?.arrayValue ?? []).compactMap(\.stringValue)
            .filter { !$0.hasPrefix("mcp__") && !resourceTools.contains($0) }
        return !builtIn.isEmpty && tools.isSuperset(of: builtIn) && json["memory_paths"] == nil
    }

    /// Whether the person turned bare mode on themselves.
    static func isChosen(in environment: [String: String]) -> Bool {
        !["", "0", "false", "no", "off"].contains((environment[variable] ?? "").lowercased())
    }
}
