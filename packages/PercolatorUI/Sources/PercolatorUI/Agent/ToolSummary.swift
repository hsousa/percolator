import Foundation
import PercolatorClient
import PercolatorProtocol

/// How a tool call looks as a one-liner: symbol tile, monospaced summary, trailing result. Pure, so it is tested.
public struct ToolSummary: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case running, success, failure }

    public let symbol: String
    public let title: String
    /// The verb `title` starts with ("Read", "Grep", ...), drawn stronger than the arguments after it (#660); nil when
    /// the title is all arguments (a command) or a sentence.
    public let lead: String?
    public let trailing: String?
    /// An edit's line counts when `trailing` is its "+N −M" (drawn green/red); nil otherwise.
    public let changes: ChangeCounts?
    public let status: Status
    /// The row opens without a click: a denial or a screenshot. Never an edit: its diff opens on demand.
    public let expandsByDefault: Bool

    public struct ChangeCounts: Equatable, Sendable {
        public let added: Int
        public let removed: Int
        /// "+N", "−M": `trailing`'s two halves.
        public var addedText: String { "+\(added)" }
        public var removedText: String { "−\(removed)" }
    }

    /// A tool call that runs a subagent: its row is a `SubagentBlock`, and the live row waits on it (#579).
    static func isSubagent(_ name: String) -> Bool { name == "Task" || name == "Agent" }

    public init(_ tool: ToolRow) {
        let input = tool.input
        let result = tool.result
        // A denied call (#812) never ran: it says so and opens, so the reason shows.
        let notRun = tool.denial == nil ? nil : String(localized: "not run", bundle: #bundle)
        status = notRun != nil ? .failure : result.map { $0.isError ? .failure : .success } ?? (tool.isAbandoned ? .success : .running)
        var symbol = "wrench.and.screwdriver"
        var title = tool.name
        var trailing: String?
        var changeCounts: ChangeCounts?
        if let percolator = Self.percolatorSummary(tool) {
            (self.symbol, self.title, expandsByDefault) = (percolator.0, percolator.1, notRun != nil || percolator.2)
            self.lead = nil
            self.changes = nil
            self.trailing = notRun ?? (result?.isError == true ? String(localized: "failed", bundle: #bundle) : nil)
            return
        }
        let kind = tool.kind
        switch kind {
        case .command?:
            symbol = "terminal"
            // The parsed commands read better than Codex's shell wrapper (`/bin/zsh -lc '…'`).
            let actions = input["commandActions"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let command = actions.isEmpty ? ToolInput.command(input) : actions.joined(separator: " && ")
            title = command?.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init)
                ?? (tool.name == "commandExecution" ? "Command" : tool.name)
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case .read?:
            symbol = "doc.text"
            title = "Read \(Self.fileName(ToolInput.path(input)))"
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case .edit?, .multiEdit?, .write?:
            symbol = kind == .write ? "square.and.pencil" : "pencil"
            title = "\(kind == .write ? "Write" : "Edit") \(Self.fileName(ToolInput.path(input)))"
            if let diff = EditDiff.lines(for: tool) {
                (trailing, changeCounts) = Self.counted(added: diff.filter { $0.kind == .added }.count,
                                                        removed: diff.filter { $0.kind == .removed }.count, failed: result?.isError == true)
            }
        case .grep?:
            symbol = "magnifyingglass"
            title = "Grep \(input["pattern"]?.stringValue ?? "")"
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case .glob?:
            symbol = "folder"
            title = "Glob \(input["pattern"]?.stringValue ?? "")"
            trailing = result.map { $0.isError ? String(localized: "failed", bundle: #bundle) : Self.lines($0.content) }
        case .webFetch?:
            symbol = "globe"
            title = "WebFetch \(input["url"]?.stringValue ?? "")"
        case .webSearch?:
            symbol = "globe"
            title = "Web search \(input["query"]?.stringValue ?? "")"
        case .applyPatch?:
            symbol = "pencil"
            let files = ToolInput.patchFiles(input)
            title = files.count == 1 ? "Edit \(Self.fileName(.string(files[0])))" : files.count > 1 ? "Edit \(files.count) files" : "Edit files"
        case .imageView?:
            symbol = "photo"
            title = "View \(Self.fileName(.string(ToolInput.path(input) ?? "")))"
        case .fileChange?:
            (symbol, title, trailing, changeCounts) = Self.fileChangeSummary(tool)
        case nil:
            (symbol, title, trailing) = Self.otherSummary(tool)
        }
        self.symbol = symbol
        self.title = title
        self.lead = Self.lead(of: tool, title: title)
        // An abandoned call may never have acted: no result words from its input either.
        (self.trailing, expandsByDefault) = (notRun ?? (tool.isAbandoned ? nil : trailing), notRun != nil)
        self.changes = notRun == nil && !tool.isAbandoned ? changeCounts : nil
    }

    /// Symbol, title and trailing of the tools no `ToolKind` covers: subagents, task lists, MCP calls; the generic tile
    /// (the wrench, the raw name) otherwise.
    private static func otherSummary(_ tool: ToolRow) -> (String, String, String?) {
        let input = tool.input
        var symbol = "wrench.and.screwdriver"
        var title = tool.name
        var trailing: String?
        switch tool.name {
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
        case "mcpToolCall":
            symbol = "puzzlepiece.extension"
            title = [input["server"]?.stringValue, input["tool"]?.stringValue].compactMap { $0 }.joined(separator: ".")
            if title.isEmpty { title = tool.name }
            trailing = tool.result?.isError == true ? String(localized: "failed", bundle: #bundle) : nil
        default:
            break
        }
        return (symbol, title, trailing)
    }

    /// Codex's `fileChange` item: symbol, title, "+N −M" and its counts. A change naming no file takes the input's path
    /// when there is a single change (#852).
    private static func fileChangeSummary(_ tool: ToolRow) -> (String, String, String?, ChangeCounts?) {
        let changes = tool.input["changes"]?.arrayValue ?? []
        let failed = tool.result?.isError == true
        let symbol = changes.allSatisfy({ $0["kind"]?.stringValue == "add" }) && !changes.isEmpty ? "square.and.pencil" : "pencil"
        let title: String
        if changes.isEmpty {
            // Codex hasn't listed the changes (yet).
            title = "Edit files"
        } else if changes.count == 1 {
            let verb = switch changes[0]["kind"]?.stringValue {
            case "add": "Write"
            case "delete": "Delete"
            default: "Edit"
            }
            let path = changes[0]["path"] ?? ToolInput.path(tool.input).map(JSONValue.string)
            title = "\(verb) \(fileName(path))"
        } else {
            title = "Edit \(changes.count) files"
        }
        guard !changes.isEmpty || failed else { return (symbol, title, nil, nil) }
        let counts = changes.map(changeCounts)
        let (trailing, changeCounts) = counted(added: counts.map(\.added).reduce(0, +), removed: counts.map(\.removed).reduce(0, +), failed: failed)
        return (symbol, title, trailing, changeCounts)
    }

    /// An edit's trailing: "failed", else "+N −M" with its counts (drawn green/red).
    private static func counted(added: Int, removed: Int, failed: Bool) -> (String, ChangeCounts?) {
        if failed { return (String(localized: "failed", bundle: #bundle), nil) }
        return (String(localized: "+\(added) −\(removed)", bundle: #bundle), ChangeCounts(added: added, removed: removed))
    }

    /// The verb a tool's title starts with, if its title has one.
    static func lead(of tool: ToolRow, title: String) -> String? {
        let verbs: [String] = switch tool.kind {
        case .read?: ["Read"]
        case .grep?: ["Grep"]
        case .glob?: ["Glob"]
        case .webFetch?: ["WebFetch"]
        case .edit?, .multiEdit?, .write?: ["Edit", "Write"]
        case .fileChange?: ["Write", "Delete", "Edit"]
        case .applyPatch?: ["Edit"]
        case .webSearch?: ["Web search"]
        case .imageView?: ["View"]
        case .command?, nil: []
        }
        return verbs.first { title.hasPrefix($0 + " ") }
    }

    /// Whether expanding the row would show anything (`ToolBody`): a denial, a diff, a picture, result text, or the raw
    /// input of a call with no result. The task-list tools (`TodoState`) have their own surface: only a denial or an
    /// error shows. A row that can't expand draws no chevron and isn't a button (#857).
    static func isExpandable(_ tool: ToolRow) -> Bool {
        if tool.denial != nil { return true }
        if TodoState.toolNames.contains(tool.name) { return tool.result?.isError == true }
        if EditDiff.lines(for: tool) != nil || !UnifiedDiff.blocks(for: tool).isEmpty { return true }
        guard let result = tool.result else { return tool.input != .null }
        if result.images?.isEmpty == false { return true }
        return !result.content.isEmpty
    }

    /// `expandsByDefault` alone, without the rest of the summary (never diffs an edit, #456): a tool row's fold default
    /// (`ToolLayout`).
    static func opensExpanded(_ tool: ToolRow) -> Bool {
        if tool.denial != nil { return true }
        guard let name = percolatorTool(tool), browserTools.contains(name) else { return false }
        return name == "browser_screenshot" && tool.result?.images?.isEmpty == false
    }

    /// The percolator MCP server's browser tools (#258, #318): Claude names them `mcp__percolator__<tool>`, Codex reports
    /// an `mcpToolCall` item with `server`/`tool`. Anything else (other servers, unknown tool names) is not one.
    static let browserTools: Set<String> = [
        "browser_open", "browser_list", "browser_snapshot", "browser_click", "browser_type", "browser_press_key",
        "browser_scroll", "browser_wait_for", "browser_navigate", "browser_back", "browser_forward", "browser_screenshot",
    ]

    /// Longest ref, key or place a title shows; the arguments are the model's, so unbounded.
    private static let browserTitleLimit = 20
    private static let browserPlaceLimit = 60

    /// The percolator MCP server's workspace tools (#67), named like the browser tools.
    private static let workspaceTools: Set<String> = [
        "workspace_layout", "workspace_open", "workspace_close", "workspace_move", "workspace_reveal", "workspace_region",
    ]

    /// Symbol, title and whether it expands, for the percolator MCP server's browser and workspace tools; nil otherwise.
    private static func percolatorSummary(_ tool: ToolRow) -> (String, String, Bool)? {
        guard let name = percolatorTool(tool) else { return nil }
        if browserTools.contains(name) {
            let expands = name == "browser_screenshot" && tool.result?.images?.isEmpty == false
            return ("globe", browserTitle(name, input: tool.input), expands)
        }
        if workspaceTools.contains(name) { return ("rectangle.split.3x1", workspaceTitle(name, input: tool.input), false) }
        return nil
    }

    /// The tool name of a percolator MCP server call, either provider's shape; nil for any other tool.
    static func percolatorTool(_ tool: ToolRow) -> String? {
        if tool.name == "mcpToolCall" {
            guard tool.input["server"]?.stringValue == "percolator" else { return nil }
            return tool.input["tool"]?.stringValue
        }
        guard tool.name.hasPrefix("mcp__percolator__") else { return nil }
        return String(tool.name.dropFirst("mcp__percolator__".count))
    }

    private static func workspaceTitle(_ tool: String, input: JSONValue) -> String {
        let arguments = input["arguments"] ?? input
        func value(_ name: String) -> String? { arguments[name]?.stringValue.map { oneLine($0, limit: browserTitleLimit) } }
        let tab = value("tab")
        let region = value("region")
        switch tool {
        case "workspace_layout": return String(localized: "Read workspace", bundle: #bundle)
        case "workspace_open":
            return value("kind").map { String(localized: "Opened \($0)", bundle: #bundle) } ?? String(localized: "Opened tab", bundle: #bundle)
        case "workspace_close":
            return tab.map { String(localized: "Closed \($0)", bundle: #bundle) } ?? String(localized: "Closed tab", bundle: #bundle)
        case "workspace_move":
            guard let tab else { return String(localized: "Moved tab", bundle: #bundle) }
            return region.map { String(localized: "Moved \(tab) to \($0)", bundle: #bundle) } ?? String(localized: "Moved \(tab)", bundle: #bundle)
        case "workspace_reveal":
            return tab.map { String(localized: "Showed \($0)", bundle: #bundle) } ?? String(localized: "Showed tab", bundle: #bundle)
        case "workspace_region":
            guard let region else { return String(localized: "Changed region", bundle: #bundle) }
            return switch arguments["collapsed"]?.boolValue {
            case true?: String(localized: "Collapsed \(region)", bundle: #bundle)
            case false?: String(localized: "Showed \(region)", bundle: #bundle)
            case nil: String(localized: "Resized \(region)", bundle: #bundle)
            }
        default: return tool
        }
    }

    /// A model-supplied value as one title line: control characters and line breaks become spaces, then capped.
    private static func oneLine(_ value: String, limit: Int) -> String {
        let flat = String(String.UnicodeScalarView(value.unicodeScalars.map {
            $0.properties.generalCategory == .control || $0.properties.generalCategory == .lineSeparator
                || $0.properties.generalCategory == .paragraphSeparator ? " " : $0
        }))
        return String(flat.prefix(limit))
    }

    private static func browserTitle(_ tool: String, input: JSONValue) -> String {
        // Codex's `mcpToolCall` nests the tool's arguments under `arguments`; Claude's input is the arguments.
        let arguments = input["arguments"] ?? input
        let ref = arguments["ref"]?.stringValue.map { oneLine($0, limit: browserTitleLimit) }
        // A local file (ADR 0022: `browser_open` `path`, or a file:// address) is named by its file.
        let place = (arguments["url"]?.stringValue.map { BrowserURL.hostAndPort($0) ?? TabPresentation.localFileName($0) ?? $0 }
            ?? arguments["path"]?.stringValue.map { fileName($0) })
            .map { oneLine($0, limit: browserPlaceLimit) }
        switch tool {
        case "browser_open":
            return place.map { String(localized: "Opened \($0)", bundle: #bundle) } ?? String(localized: "Opened page", bundle: #bundle)
        case "browser_navigate":
            return place.map { String(localized: "Went to \($0)", bundle: #bundle) } ?? String(localized: "Went to page", bundle: #bundle)
        case "browser_list": return String(localized: "Listed tabs", bundle: #bundle)
        case "browser_snapshot": return String(localized: "Read page", bundle: #bundle)
        case "browser_click":
            return ref.map { String(localized: "Clicked \($0)", bundle: #bundle) } ?? String(localized: "Clicked", bundle: #bundle)
        case "browser_type":
            return ref.map { String(localized: "Typed into \($0)", bundle: #bundle) } ?? String(localized: "Typed", bundle: #bundle)
        case "browser_press_key":
            let key = arguments["key"]?.stringValue.map { oneLine($0, limit: browserTitleLimit) }
            return key.map { String(localized: "Pressed \($0)", bundle: #bundle) } ?? String(localized: "Pressed key", bundle: #bundle)
        case "browser_scroll": return String(localized: "Scrolled page", bundle: #bundle)
        case "browser_wait_for": return String(localized: "Waited for page", bundle: #bundle)
        case "browser_back": return String(localized: "Went back", bundle: #bundle)
        case "browser_forward": return String(localized: "Went forward", bundle: #bundle)
        case "browser_screenshot": return String(localized: "Took screenshot", bundle: #bundle)
        default: return tool
        }
    }

    private static func fileName(_ path: JSONValue?) -> String { fileName(path?.stringValue) }

    private static func fileName(_ path: String?) -> String {
        guard let path else { return "" }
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
