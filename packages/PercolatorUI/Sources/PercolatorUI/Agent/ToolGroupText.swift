import Foundation
import PercolatorProtocol

/// What a tool group (#580) reads as: its header, one phrase per kind of call in the order each kind first ran
/// ("Ran 2 commands, read 3 files") or, while it works, what the agent last said it does (#1291), and each call's entry
/// line, a verb and its subject. Pure, so it is tested.
public enum ToolGroupText {
    /// The kinds the header counts; calls of one kind share a phrase.
    enum Kind: Equatable, Sendable {
        case subagent, command, read, edit, search, fetch, skill, image, todos
        case browser, simulator, workspace, sessions, disk, history, editor, project, panels, other
    }

    /// One entry line: `verb` drawn secondary (nil when the subject is a sentence of its own), `subject` primary.
    public struct Entry: Equatable, Sendable {
        public let verb: String?
        public let subject: String

        public init(verb: String?, subject: String) {
            self.verb = verb
            self.subject = subject
        }
    }

    /// Kinds past this many are counted as "+N more" calls.
    static let shownKinds = 3

    static func kind(of tool: ToolRow) -> Kind {
        if ToolSummary.isSubagent(tool.name) { return .subagent }
        if let family = ToolSummary.percolatorTool(tool)?.family {
            return switch family {
            case .browser: .browser
            case .simulator: .simulator
            case .workspace: .workspace
            case .sessions: .sessions
            case .disk: .disk
            case .history: .history
            case .editor: .editor
            case .project: .project
            case .panels: .panels
            }
        }
        switch tool.kind {
        case .command?: return .command
        case .read?: return .read
        case .edit?, .multiEdit?, .write?, .fileChange?, .applyPatch?: return .edit
        case .grep?, .glob?, .webSearch?: return .search
        case .webFetch?: return .fetch
        case .imageView?: return .image
        // Never in a group (`TranscriptBuilder.joinsRun`).
        case .imageGeneration?: return .other
        case nil: break
        }
        switch tool.name {
        case "Skill": return .skill
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet": return .todos
        default: return .other
        }
    }

    /// The header's words: while the group works (`ToolGroup.isWorking`), its newest thought on one line
    /// (`ToolGroup.latestThought`) when it has one; else `header`.
    public static func title(_ group: ToolGroup) -> String {
        if group.isWorking, let thought = group.latestThought { return thought }
        return header(group)
    }

    /// The edits' line counts summed (shown after the header as "+N −M"); nil without an edit that counted any.
    public static func changes(_ group: ToolGroup) -> ToolSummary.ChangeCounts? {
        let counts = group.tools.compactMap { ToolSummary($0).changes }
        guard !counts.isEmpty else { return nil }
        return ToolSummary.ChangeCounts(added: counts.reduce(0) { $0 + $1.added }, removed: counts.reduce(0) { $0 + $1.removed })
    }

    /// The header: a phrase per kind in first-seen order, past the first `shownKinds` ", +N more" (the calls left), the
    /// first phrase capitalized. A kind with a call still running says so ("Running 2 commands, read a file").
    public static func header(_ group: ToolGroup) -> String {
        var kinds: [(kind: Kind, count: Int, running: Bool)] = []
        for tool in group.tools {
            let kind = kind(of: tool)
            if let index = kinds.firstIndex(where: { $0.kind == kind }) {
                kinds[index].count += 1
                kinds[index].running = kinds[index].running || tool.isRunning
            } else {
                kinds.append((kind, 1, tool.isRunning))
            }
        }
        var phrases = kinds.prefix(shownKinds).map { phrase($0.kind, count: $0.count, running: $0.running) }
        let rest = kinds.dropFirst(shownKinds).reduce(0) { $0 + $1.count }
        if rest > 0 { phrases.append(String(localized: "+\(rest) more", bundle: #bundle)) }
        let text = phrases.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// A call's line: its `description` when it has one (first line), else its one-line title without the title's own
    /// verb; the verb from its kind, present while the call runs ("Running"), past once it ended ("Ran").
    public static func entry(_ tool: ToolRow) -> Entry {
        let summary = ToolSummary(tool)
        let described = tool.input["description"]?.stringValue?
            .split(separator: "\n", omittingEmptySubsequences: true).first
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let titleSubject: String
        // A command's lead is its program (#1119), part of the subject; only a verb lead gives way to the kind's verb.
        if tool.kind != .command, let lead = summary.lead, summary.title.hasPrefix(lead + " ") {
            titleSubject = String(summary.title.dropFirst(lead.count + 1))
        } else {
            titleSubject = summary.title
        }
        let subject = kind(of: tool) == .skill ? tool.input["skill"]?.stringValue ?? titleSubject : titleSubject
        return Entry(verb: verb(kind(of: tool), lead: summary.lead, running: tool.isRunning), subject: described ?? subject)
    }

    private static func verb(_ kind: Kind, lead: String?, running: Bool) -> String? {
        let tenses: (present: String, past: String)? = switch kind {
        case .command: (String(localized: "Running", bundle: #bundle), String(localized: "Ran", bundle: #bundle))
        case .read: (String(localized: "Reading", bundle: #bundle), String(localized: "Read", bundle: #bundle))
        case .edit: editTenses(lead)
        case .search: (String(localized: "Searching", bundle: #bundle), String(localized: "Searched", bundle: #bundle))
        case .fetch: (String(localized: "Fetching", bundle: #bundle), String(localized: "Fetched", bundle: #bundle))
        case .skill: (String(localized: "Running skill", bundle: #bundle), String(localized: "Ran skill", bundle: #bundle))
        case .image: (String(localized: "Viewing", bundle: #bundle), String(localized: "Viewed", bundle: #bundle))
        case .subagent: (String(localized: "Running subagent", bundle: #bundle), String(localized: "Ran subagent", bundle: #bundle))
        case .todos, .browser, .simulator, .workspace, .sessions, .disk, .history, .editor, .project, .panels, .other: nil
        }
        return running ? tenses?.present : tenses?.past
    }

    private static func editTenses(_ lead: String?) -> (present: String, past: String) {
        switch lead {
        case "Write": (String(localized: "Writing", bundle: #bundle), String(localized: "Wrote", bundle: #bundle))
        case "Delete": (String(localized: "Deleting", bundle: #bundle), String(localized: "Deleted", bundle: #bundle))
        default: (String(localized: "Editing", bundle: #bundle), String(localized: "Edited", bundle: #bundle))
        }
    }

    /// One kind's phrase, lowercase (the header capitalizes its first).
    static func phrase(_ kind: Kind, count: Int, running: Bool) -> String {
        let one = count == 1
        switch (kind, running) {
        case (.subagent, false):
            return one ? String(localized: "ran a subagent", bundle: #bundle) : String(localized: "ran \(count) subagents", bundle: #bundle)
        case (.subagent, true):
            return one ? String(localized: "running a subagent", bundle: #bundle) : String(localized: "running \(count) subagents", bundle: #bundle)
        case (.command, false):
            return one ? String(localized: "ran a command", bundle: #bundle) : String(localized: "ran \(count) commands", bundle: #bundle)
        case (.command, true):
            return one ? String(localized: "running a command", bundle: #bundle) : String(localized: "running \(count) commands", bundle: #bundle)
        case (.read, false):
            return one ? String(localized: "read a file", bundle: #bundle) : String(localized: "read \(count) files", bundle: #bundle)
        case (.read, true):
            return one ? String(localized: "reading a file", bundle: #bundle) : String(localized: "reading \(count) files", bundle: #bundle)
        case (.edit, false):
            return one ? String(localized: "edited a file", bundle: #bundle) : String(localized: "edited \(count) files", bundle: #bundle)
        case (.edit, true):
            return one ? String(localized: "editing a file", bundle: #bundle) : String(localized: "editing \(count) files", bundle: #bundle)
        case (.search, false):
            return one ? String(localized: "ran a search", bundle: #bundle) : String(localized: "ran \(count) searches", bundle: #bundle)
        case (.search, true):
            return one ? String(localized: "running a search", bundle: #bundle) : String(localized: "running \(count) searches", bundle: #bundle)
        case (.fetch, false):
            return one ? String(localized: "fetched a page", bundle: #bundle) : String(localized: "fetched \(count) pages", bundle: #bundle)
        case (.fetch, true):
            return one ? String(localized: "fetching a page", bundle: #bundle) : String(localized: "fetching \(count) pages", bundle: #bundle)
        case (.skill, false):
            return one ? String(localized: "ran a skill", bundle: #bundle) : String(localized: "ran \(count) skills", bundle: #bundle)
        case (.skill, true):
            return one ? String(localized: "running a skill", bundle: #bundle) : String(localized: "running \(count) skills", bundle: #bundle)
        case (.image, false):
            return one ? String(localized: "viewed an image", bundle: #bundle) : String(localized: "viewed \(count) images", bundle: #bundle)
        case (.image, true):
            return one ? String(localized: "viewing an image", bundle: #bundle) : String(localized: "viewing \(count) images", bundle: #bundle)
        // Todo and percolator calls are steps of one thing: no count.
        case (.todos, false): return String(localized: "updated todos", bundle: #bundle)
        case (.todos, true): return String(localized: "updating todos", bundle: #bundle)
        case (.browser, false): return String(localized: "used the browser", bundle: #bundle)
        case (.browser, true): return String(localized: "using the browser", bundle: #bundle)
        case (.simulator, false): return String(localized: "used the simulator", bundle: #bundle)
        case (.simulator, true): return String(localized: "using the simulator", bundle: #bundle)
        case (.workspace, false): return String(localized: "used the workspace", bundle: #bundle)
        case (.workspace, true): return String(localized: "using the workspace", bundle: #bundle)
        case (.sessions, false): return String(localized: "managed sessions", bundle: #bundle)
        case (.sessions, true): return String(localized: "managing sessions", bundle: #bundle)
        case (.disk, false): return String(localized: "managed disk space", bundle: #bundle)
        case (.disk, true): return String(localized: "managing disk space", bundle: #bundle)
        case (.history, false): return String(localized: "looked through history", bundle: #bundle)
        case (.history, true): return String(localized: "looking through history", bundle: #bundle)
        case (.editor, false): return String(localized: "used your editor", bundle: #bundle)
        case (.editor, true): return String(localized: "using your editor", bundle: #bundle)
        case (.project, false): return String(localized: "used the project settings", bundle: #bundle)
        case (.project, true): return String(localized: "using the project settings", bundle: #bundle)
        case (.panels, false): return String(localized: "worked on panels", bundle: #bundle)
        case (.panels, true): return String(localized: "working on panels", bundle: #bundle)
        case (.other, false):
            return one ? String(localized: "used a tool", bundle: #bundle) : String(localized: "used \(count) tools", bundle: #bundle)
        case (.other, true):
            return one ? String(localized: "using a tool", bundle: #bundle) : String(localized: "using \(count) tools", bundle: #bundle)
        }
    }
}
