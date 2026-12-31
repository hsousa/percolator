import Foundation
import PercolatorClient
import PercolatorProtocol

/// How a tool call looks as a one-liner: symbol tile, monospaced summary, trailing result. Pure, so it is tested.
public struct ToolSummary: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case running, success, failure }

    public let symbol: String
    public let title: String
    /// The verb `title` starts with ("Read", "Grep", ...) or a command's program ("git", #1119), drawn stronger than the
    /// arguments after it (#660); nil when the title is a sentence.
    public let lead: String?
    public let trailing: String?
    /// An edit's line counts when `trailing` is its "+N −M" (drawn green/red); nil otherwise.
    public let changes: ChangeCounts?
    public let status: Status
    /// The row opens without a click: a denial, a screenshot or a generated image. Never an edit: its diff opens on demand.
    public let expandsByDefault: Bool

    public struct ChangeCounts: Equatable, Sendable {
        public let added: Int
        public let removed: Int
        /// "+N", "−M": `trailing`'s two halves.
        public var addedText: String { DiffMarks.count(added, .added) }
        public var removedText: String { DiffMarks.count(removed, .removed) }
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
        // The title is a command line (not the tool's name standing in for a missing one).
        var isCommandLine = false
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
            let firstLine = command?.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init)
            isCommandLine = firstLine != nil
            title = firstLine ?? (tool.name == "commandExecution" ? "Command" : tool.name)
            trailing = Self.outcome(of: result)
        case .read?:
            symbol = "doc.text"
            title = "Read \(Self.fileName(ToolInput.path(input)))"
            trailing = Self.outcome(of: result)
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
            trailing = Self.outcome(of: result)
        case .glob?:
            symbol = "folder"
            title = "Glob \(input["pattern"]?.stringValue ?? "")"
            trailing = Self.outcome(of: result)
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
        case .imageGeneration?:
            symbol = "photo"
            (title, trailing) = Self.imageGenerationSummary(tool)
        case .fileChange?:
            (symbol, title, trailing, changeCounts) = Self.fileChangeSummary(tool)
        case nil:
            (symbol, title, trailing) = Self.otherSummary(tool)
        }
        self.symbol = symbol
        self.title = title
        self.lead = Self.lead(of: tool, title: title, isCommand: isCommandLine)
        // An abandoned call may never have acted: no result words from its input either.
        (self.trailing, expandsByDefault) = (notRun ?? (tool.isAbandoned ? nil : trailing), Self.opensExpanded(tool))
        self.changes = notRun == nil && !tool.isAbandoned ? changeCounts : nil
    }

    /// "failed" or the output's line count; nil without a result, and for one not fetched yet (#1704).
    private static func outcome(of result: ToolResult?) -> String? {
        guard let result else { return nil }
        if result.isError { return String(localized: "failed", bundle: #bundle) }
        return result.leftOut == true ? nil : lines(result.content)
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

    /// A generated image's title, and "failed" when there is none (#1310).
    private static func imageGenerationSummary(_ tool: ToolRow) -> (String, String?) {
        if tool.isRunning { return (String(localized: "Generating an image", bundle: #bundle), nil) }
        if tool.result?.isError == false { return (String(localized: "Generated an image", bundle: #bundle), nil) }
        // Failed, or it never finished.
        let trailing = tool.result == nil ? nil : String(localized: "failed", bundle: #bundle)
        return (String(localized: "Image generation", bundle: #bundle), trailing)
    }

    /// An edit's trailing: "failed", else "+N −M" with its counts (drawn green/red).
    private static func counted(added: Int, removed: Int, failed: Bool) -> (String, ChangeCounts?) {
        if failed { return (String(localized: "failed", bundle: #bundle), nil) }
        let changes = ChangeCounts(added: added, removed: removed)
        return (changes.addedText + " " + changes.removedText, changes)
    }

    /// The verb a tool's title starts with, if its title has one; a command's program (`commandLead`).
    static func lead(of tool: ToolRow, title: String, isCommand: Bool) -> String? {
        if isCommand { return commandLead(title) }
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
        case .command?, .imageGeneration?, nil: []
        }
        return verbs.first { title.hasPrefix($0 + " ") }
    }

    /// A command line's program, as Read/Edit's verb (#1119): its first word, through any leading `NAME=value`
    /// assignments so the lead stays the title's prefix. Nil when it starts with a space, is empty, or is all assignments.
    static func commandLead(_ command: String) -> String? {
        var end = command.startIndex
        while end < command.endIndex, !command[end].isWhitespace {
            let word = command[end...].prefix { !$0.isWhitespace }
            end = word.endIndex
            guard isAssignment(word) else { return String(command[..<end]) }
            end = command[end...].firstIndex { !$0.isWhitespace } ?? command.endIndex
        }
        return nil
    }

    /// `NAME=value`, a shell variable name before the `=`.
    private static func isAssignment(_ word: Substring) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals > word.startIndex else { return false }
        let name = word[..<equals]
        return name.first.map { $0 == "_" || $0.isASCII && $0.isLetter } == true
            && name.allSatisfy { $0 == "_" || $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Whether expanding the row would show anything (`ToolBody`): a denial, a diff, a picture, result text, or the raw
    /// input of a call with no result. The task-list tools (`TodoState`) have their own surface: only a denial or an
    /// error shows. A row that can't expand draws no chevron and isn't a button (#857).
    static func isExpandable(_ tool: ToolRow) -> Bool {
        if tool.denial != nil { return true }
        // A generated image shows outside the fold (#1310): only its prompt or error folds.
        if tool.kind == .imageGeneration { return tool.result?.content.trimmingBlankLines.isEmpty == false }
        if TodoState.toolNames.contains(tool.name) { return tool.result?.isError == true }
        if EditDiff.lines(for: tool) != nil || !UnifiedDiff.blocks(for: tool).isEmpty { return true }
        guard let result = tool.result else { return tool.input != .null }
        if result.leftOut == true { return true }
        if result.images?.isEmpty == false { return true }
        return !result.content.trimmingBlankLines.isEmpty
    }

    /// `expandsByDefault` alone, without the rest of the summary (never diffs an edit, #456): a tool row's fold default
    /// (`ToolLayout`).
    static func opensExpanded(_ tool: ToolRow) -> Bool {
        if tool.denial != nil { return true }
        guard tool.result?.images?.isEmpty == false else { return false }
        return percolatorTool(tool) == .browserScreenshot
    }

    /// A model-supplied value as one title line: control characters, line breaks and bidirectional overrides become
    /// spaces, then capped.
    static func oneLine(_ value: String, limit: Int) -> String {
        let flat = String(String.UnicodeScalarView(value.unicodeScalars.map {
            $0.properties.generalCategory == .control || $0.properties.generalCategory == .lineSeparator
                || $0.properties.generalCategory == .paragraphSeparator || $0.properties.isBidiControl ? " " : $0
        }))
        return String(flat.prefix(limit))
    }

    private static func fileName(_ path: JSONValue?) -> String { fileName(path?.stringValue) }

    static func fileName(_ path: String?) -> String {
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
