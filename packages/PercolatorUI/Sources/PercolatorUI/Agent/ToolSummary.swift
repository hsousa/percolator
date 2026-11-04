import Foundation
import PercolatorClient
import PercolatorProtocol

/// How a tool call looks as a one-liner: symbol tile, monospaced summary, trailing result. Pure, so it is tested.
public struct ToolSummary: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case running, success, failure }

    public let symbol: String
    public let title: String
    public let trailing: String?
    public let status: Status
    /// Small edits show their diff without a click.
    public let expandsByDefault: Bool

    public static let smallEditLineLimit = 15

    public init(_ tool: ToolRow) {
        let input = tool.input
        let result = tool.result
        status = result.map { $0.isError ? .failure : .success } ?? .running
        var symbol = "wrench.and.screwdriver"
        var title = tool.name
        var trailing: String?
        var expands = false
        if let browser = Self.browserTool(tool) {
            self.symbol = "globe"
            self.title = Self.browserTitle(browser, input: input)
            self.trailing = result?.isError == true ? String(localized: "failed", bundle: #bundle) : nil
            expandsByDefault = false
            return
        }
        switch tool.name {
        case "Bash":
            symbol = "terminal"
            title = input["command"]?.stringValue?.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? "Bash"
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case "Read":
            symbol = "doc.text"
            title = "Read \(Self.fileName(input["file_path"]))"
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case "Edit", "MultiEdit", "Write":
            symbol = tool.name == "Write" ? "square.and.pencil" : "pencil"
            title = "\(tool.name == "MultiEdit" ? "Edit" : tool.name) \(Self.fileName(input["file_path"]))"
            if let diff = EditDiff.lines(for: tool) {
                let added = diff.filter { $0.kind == .added }.count
                let removed = diff.filter { $0.kind == .removed }.count
                trailing = result?.isError == true
                    ? String(localized: "failed", bundle: #bundle)
                    : String(localized: "+\(added) −\(removed)", bundle: #bundle)
                expands = diff.count <= Self.smallEditLineLimit
            }
        case "Grep":
            symbol = "magnifyingglass"
            title = "Grep \(input["pattern"]?.stringValue ?? "")"
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case "Glob":
            symbol = "folder"
            title = "Glob \(input["pattern"]?.stringValue ?? "")"
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case "Task", "Agent":
            symbol = "diamond"
            title = input["description"]?.stringValue ?? String(localized: "Subagent", bundle: #bundle)
        case "TodoWrite":
            symbol = "checklist"
            title = String(localized: "Updated todos", bundle: #bundle)
            let todos = TodoState.items(in: input)
            let done = todos.filter { $0.status == .completed }.count
            trailing = String(localized: "\(done)/\(todos.count) done", bundle: #bundle)
        case "TaskCreate":
            symbol = "checklist"
            title = String(localized: "Created task: \(input["subject"]?.stringValue ?? "")", bundle: #bundle)
        case "TaskUpdate":
            symbol = "checklist"
            let id = TodoState.taskID(in: input) ?? "?"
            let status = input["status"]?.stringValue
            title = status == "deleted"
                ? String(localized: "Deleted task #\(id)", bundle: #bundle)
                : String(localized: "Task #\(id) → \(status?.replacing("_", with: " ") ?? "updated")", bundle: #bundle)
        case "TaskList":
            symbol = "checklist"
            title = String(localized: "Listed tasks", bundle: #bundle)
        case "TaskGet":
            symbol = "checklist"
            title = String(localized: "Read task #\(TodoState.taskID(in: input) ?? "?")", bundle: #bundle)
        case "WebFetch", "WebSearch":
            symbol = "globe"
            title = "\(tool.name) \(input["url"]?.stringValue ?? input["query"]?.stringValue ?? "")"
        // Codex's items (the provider names a row after its item type).
        case "commandExecution":
            symbol = "terminal"
            // The parsed commands read better than the shell wrapper (`/bin/zsh -lc '…'`).
            let actions = input["commandActions"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let command = actions.isEmpty ? input["command"]?.stringValue : actions.joined(separator: " && ")
            title = command?.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? "Command"
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case "fileChange":
            let changes = input["changes"]?.arrayValue ?? []
            symbol = changes.allSatisfy({ $0["kind"]?.stringValue == "add" }) && !changes.isEmpty ? "square.and.pencil" : "pencil"
            if changes.isEmpty {
                // Codex hasn't listed the changes (yet).
                title = "Edit files"
            } else if changes.count == 1 {
                let verb = switch changes[0]["kind"]?.stringValue {
                case "add": "Write"
                case "delete": "Delete"
                default: "Edit"
                }
                title = "\(verb) \(Self.fileName(changes[0]["path"]))"
            } else {
                title = "Edit \(changes.count) files"
            }
            let counts = changes.map(Self.changeCounts)
            let added = counts.map(\.added).reduce(0, +)
            let removed = counts.map(\.removed).reduce(0, +)
            trailing = if result?.isError == true {
                String(localized: "failed", bundle: #bundle)
            } else if changes.isEmpty {
                nil
            } else {
                String(localized: "+\(added) −\(removed)", bundle: #bundle)
            }
        case "mcpToolCall":
            symbol = "puzzlepiece.extension"
            title = [input["server"]?.stringValue, input["tool"]?.stringValue].compactMap { $0 }.joined(separator: ".")
            if title.isEmpty { title = tool.name }
            trailing = result?.isError == true ? String(localized: "failed", bundle: #bundle) : nil
        case "webSearch":
            symbol = "globe"
            title = "Web search \(input["query"]?.stringValue ?? "")"
        case "imageView":
            symbol = "photo"
            title = "View \(Self.fileName(input["path"]))"
        default:
            break
        }
        self.symbol = symbol
        self.title = title
        self.trailing = trailing
        expandsByDefault = expands
    }

    /// The percolator MCP server's browser tools: Claude names them `mcp__percolator__<tool>`, Codex reports an
    /// `mcpToolCall` item with `server`/`tool`. Anything else (other servers, unknown tool names) is not one.
    private static let browserTools: Set<String> = ["browser_open", "browser_list", "browser_close"]

    private static func browserTool(_ tool: ToolRow) -> String? {
        let name: String
        if tool.name == "mcpToolCall" {
            guard tool.input["server"]?.stringValue == "percolator", let codexTool = tool.input["tool"]?.stringValue else { return nil }
            name = codexTool
        } else if tool.name.hasPrefix("mcp__percolator__") {
            name = String(tool.name.dropFirst("mcp__percolator__".count))
        } else {
            return nil
        }
        return browserTools.contains(name) ? name : nil
    }

    private static func browserTitle(_ tool: String, input: JSONValue) -> String {
        switch tool {
        case "browser_open":
            // Codex's `mcpToolCall` nests the tool's arguments under `arguments`; Claude's input is the arguments.
            let arguments = input["arguments"] ?? input
            guard let url = arguments["url"]?.stringValue else { return String(localized: "Opened page", bundle: #bundle) }
            let place = BrowserURL.hostAndPort(url) ?? url
            return String(localized: "Opened \(place)", bundle: #bundle)
        case "browser_list":
            return String(localized: "Listed tabs", bundle: #bundle)
        default:
            return String(localized: "Closed tab", bundle: #bundle)
        }
    }

    private static func fileName(_ path: JSONValue?) -> String {
        guard let path = path?.stringValue else { return "" }
        return (path as NSString).lastPathComponent
    }

    /// Lines a Codex file change adds and removes: a new file's content is all added, a deleted one's all removed, and an
    /// update's unified diff counts its `+` and `-` lines (not the `+++`/`---` headers).
    private static func changeCounts(_ change: JSONValue) -> (added: Int, removed: Int) {
        let diff = change["diff"]?.stringValue ?? ""
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        let count = diff.isEmpty ? 0 : lines.count - (diff.hasSuffix("\n") ? 1 : 0)
        switch change["kind"]?.stringValue {
        case "add": return (count, 0)
        case "delete": return (0, count)
        default:
            let added = lines.count { $0.hasPrefix("+") && !$0.hasPrefix("+++") }
            let removed = lines.count { $0.hasPrefix("-") && !$0.hasPrefix("---") }
            return (added, removed)
        }
    }

    private static func lines(_ text: String) -> String {
        let count = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
        return count == 1 ? String(localized: "1 line", bundle: #bundle) : String(localized: "\(count) lines", bundle: #bundle)
    }
}
