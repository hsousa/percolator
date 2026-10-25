import Foundation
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
        default:
            break
        }
        self.symbol = symbol
        self.title = title
        self.trailing = trailing
        expandsByDefault = expands
    }

    private static func fileName(_ path: JSONValue?) -> String {
        guard let path = path?.stringValue else { return "" }
        return (path as NSString).lastPathComponent
    }

    private static func lines(_ text: String) -> String {
        let count = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
        return count == 1 ? String(localized: "1 line", bundle: #bundle) : String(localized: "\(count) lines", bundle: #bundle)
    }
}
