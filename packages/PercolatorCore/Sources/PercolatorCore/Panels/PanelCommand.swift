import Foundation
import PercolatorProtocol

/// A panel verb (`PanelVerb`, ADR 0050) typed and checked by the daemon when a person's click runs it (#1424, #1425). THE
/// list of verbs this daemon runs; any other is refused.
enum PanelCommand: Equatable, Sendable {
    case sessionCreate(PanelSessionCreate)
    /// A session by id, else the panel's project's session on `branch` (made there when none).
    case sessionOpen(session: SessionID?, branch: String?)
    /// http(s) only: a browser tab of the panel's session.
    case openURL(String)
    /// A file of the panel's session (read scope as `preview.open`), selected at `line`/`column` (1-based) when given.
    case openFile(path: String, line: Int?, column: Int?)
    case panelOpen(panel: String, props: [String: JSONValue]?, region: LayoutRegion?)
    case copy(String)
    case refresh
    /// Runs the panel's program with a `callback` event: `id` and the verb's other fields (`args`).
    case callback(id: String, arguments: [String: JSONValue])
    /// A command in a terminal tab of the panel's session, rerun in the tab's terminal of the same name once it exited.
    case terminalRun(PanelTerminalRun)
    /// A prompt to the session's main agent (queued while a turn runs), as if typed.
    case agentPrompt(String)
    /// Text, or a session file as an attachment, into the main agent's composer draft on the clicking device; never sent.
    case composerInsert(PanelComposerContent)
    /// The panel's own settings sheet on the clicking device (#1568); writes nothing.
    case settingsOpen

    /// THE verb names this daemon runs (`PanelSchema` lists them for authors).
    enum Verb: String, CaseIterable, Sendable {
        case sessionCreate = "session.create"
        case sessionOpen = "session.open"
        case openURL = "open.url"
        case openFile = "open.file"
        case panelOpen = "panel.open"
        case copy
        case refresh
        case callback
        case terminalRun = "terminal.run"
        case agentPrompt = "agent.prompt"
        case composerInsert = "composer.insert"
        case settingsOpen = "settings.open"

        /// Whether a callback run may print it as its `then`: no second callback, no refresh (the run just redrew).
        var isChainable: Bool { self != .callback && self != .refresh }

        /// Whether a click may run it only when `panel.json`'s `capabilities` declares it (#1478): what reaches past the
        /// panel (sessions, terminals, the agent, the web). The rest stay inside it and are always allowed.
        var needsCapability: Bool {
            switch self {
            case .sessionCreate, .sessionOpen, .openURL, .terminalRun, .agentPrompt, .composerInsert: true
            case .openFile, .panelOpen, .copy, .refresh, .callback, .settingsOpen: false
            }
        }
    }

    static func parse(_ verb: PanelVerb) throws(ProtocolError) -> PanelCommand {
        let fields = Fields(verb: verb)
        guard let name = Verb(rawValue: verb.verb) else {
            throw ProtocolError(code: .invalidRequest, message: "This Percolator can't run the panel verb \(verb.verb)")
        }
        switch name {
        case .sessionCreate:
            let project = try fields.string("project")
            let projectID = try project.map { text throws(ProtocolError) -> ProjectID in
                guard let id = ProjectID(string: text) else { throw fields.bad("project", "isn't a project id") }
                return id
            }
            let remote = try fields.string("remote")
            guard remote == nil || projectID == nil else { throw fields.bad("remote", "and project can't both be given") }
            let worktree = try fields.bool("worktree")
            let branch = try fields.string("branch")
            guard worktree != false || branch == nil else { throw fields.bad("branch", "needs a worktree") }
            return .sessionCreate(PanelSessionCreate(
                remote: remote, project: projectID, name: try fields.string("name"), prompt: try fields.string("prompt"),
                worktree: worktree, branch: branch,
                provider: try fields.string("provider").map(ProviderID.init(rawValue:)), autoName: try fields.bool("autoName"),
                issue: try fields.string("issue")))
        case .sessionOpen:
            let session = try fields.string("session").map { text throws(ProtocolError) -> SessionID in
                guard let id = SessionID(string: text) else { throw fields.bad("session", "isn't a session id") }
                return id
            }
            let branch = try fields.string("branch")
            guard (session == nil) != (branch == nil) else {
                throw ProtocolError(code: .invalidRequest, message: "session.open needs one of session or branch")
            }
            return .sessionOpen(session: session, branch: branch)
        case .openURL:
            let url = try fields.required("url")
            guard let scheme = URL(string: url)?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                throw fields.bad("url", "isn't an http or https link")
            }
            return .openURL(url)
        case .openFile:
            let line = try fields.position("line")
            let column = try fields.position("column")
            guard column == nil || line != nil else { throw fields.bad("column", "needs a line") }
            return .openFile(path: try fields.required("path"), line: line, column: column)
        case .panelOpen:
            let props = try fields.object("props")
            if let props, !PanelTab.fits(props) { throw fields.bad("props", "are over \(PanelTab.maxJSONBytes / 1024) KB") }
            let region = try fields.string("region").map { text throws(ProtocolError) -> LayoutRegion in
                guard let region = LayoutRegion.allCases.first(where: { $0.rawValue == text }) else {
                    throw fields.bad("region", "isn't main, bottom or side")
                }
                return region
            }
            return .panelOpen(panel: try fields.required("panel"), props: props, region: region)
        case .copy:
            guard let text = verb.arguments["text"]?.stringValue else { throw fields.bad("text", "is missing") }
            return .copy(text)
        case .refresh:
            return .refresh
        case .callback:
            var arguments = verb.arguments
            arguments["id"] = nil
            return .callback(id: try fields.required("id"), arguments: arguments)
        case .terminalRun:
            let command = try fields.required("command")
            guard command.utf8.count <= PanelTerminalRun.maxCommandBytes else {
                throw fields.bad("command", "is over \(PanelTerminalRun.maxCommandBytes / 1024) KB")
            }
            let terminal = try fields.string("terminal")
            guard (terminal?.count ?? 0) <= PanelTerminalRun.maxNameLength else {
                throw fields.bad("terminal", "is over \(PanelTerminalRun.maxNameLength) characters")
            }
            let close = try fields.string("close")
            guard close == nil || close == "never" || close == "onSuccess" else { throw fields.bad("close", "isn't never or onSuccess") }
            return .terminalRun(PanelTerminalRun(
                command: command, terminal: terminal, cwd: try fields.string("cwd"), closeOnSuccess: close == "onSuccess"))
        case .agentPrompt:
            return .agentPrompt(try fields.required("text"))
        case .composerInsert:
            let text = verb.arguments["text"].flatMap { $0 == .null ? nil : $0 }
            let path = try fields.string("path")
            guard (text == nil) != (path == nil) else {
                throw ProtocolError(code: .invalidRequest, message: "composer.insert needs one of text or path")
            }
            if let path { return .composerInsert(.path(path)) }
            guard let text = text?.stringValue, !text.isEmpty else { throw fields.bad("text", "isn't a non-empty string") }
            return .composerInsert(.text(text))
        case .settingsOpen:
            return .settingsOpen
        }
    }

    /// Whether a callback run may print this as its `then`: no second callback, no refresh (the run just redrew).
    var isChainable: Bool {
        switch self {
        case .callback, .refresh: false
        default: true
        }
    }

    /// A verb's fields, read strictly: present but of the wrong type is the author's mistake, not absent.
    private struct Fields {
        let verb: PanelVerb

        func bad(_ field: String, _ problem: String) -> ProtocolError {
            ProtocolError(code: .invalidRequest, message: "\(verb.verb)'s \(field) \(problem)")
        }

        func string(_ field: String) throws(ProtocolError) -> String? {
            guard let value = verb.arguments[field], value != .null else { return nil }
            guard let text = value.stringValue, !text.isEmpty else { throw bad(field, "isn't a non-empty string") }
            return text
        }

        func required(_ field: String) throws(ProtocolError) -> String {
            guard let text = try string(field) else { throw bad(field, "is missing") }
            return text
        }

        func bool(_ field: String) throws(ProtocolError) -> Bool? {
            guard let value = verb.arguments[field], value != .null else { return nil }
            guard let flag = value.boolValue else { throw bad(field, "isn't true or false") }
            return flag
        }

        /// A 1-based line or column.
        func position(_ field: String) throws(ProtocolError) -> Int? {
            guard let value = verb.arguments[field], value != .null else { return nil }
            guard case .number(let number) = value, number >= 1, number <= Double(Int32.max), number == number.rounded() else {
                throw bad(field, "isn't a whole number from 1")
            }
            return Int(number)
        }

        func object(_ field: String) throws(ProtocolError) -> [String: JSONValue]? {
            guard let value = verb.arguments[field], value != .null else { return nil }
            guard case .object(let object) = value else { throw bad(field, "isn't an object") }
            return object
        }
    }
}

/// `terminal.run`'s fields.
struct PanelTerminalRun: Equatable, Sendable {
    /// Run by the login shell (`-c`), like a preset's command.
    var command: String
    /// The terminal's name: clicks with the same one rerun in one terminal. nil: the command is the name.
    var terminal: String?
    /// Relative to the workspace root, or absolute; nil: the root.
    var cwd: String?
    /// `close: onSuccess`: the terminal closes when the command exits 0.
    var closeOnSuccess: Bool

    static let maxCommandBytes = 8 * 1024
    static let maxNameLength = 64
}

/// `composer.insert`'s content.
enum PanelComposerContent: Equatable, Sendable {
    case text(String)
    /// A file of the panel's session (read scope as `open.file`), attached as a `[File #n]` chip.
    case path(String)
}

/// `session.create`'s fields. No `settings`: a panel can't pick a permission mode; the session gets the project's defaults.
struct PanelSessionCreate: Equatable, Sendable {
    /// A git remote resolved among this host's projects (`ProjectResolver`); nil with `project` nil = the panel's project.
    var remote: String?
    var project: ProjectID?
    var name: String?
    var prompt: String?
    /// A new worktree, or the project root; nil = a worktree with `branch`, else the project's default workspace.
    var worktree: Bool?
    var branch: String?
    var provider: ProviderID?
    var autoName: Bool?
    /// The address of the issue the session is about (#1649); one that isn't an issue's is refused (`WorkItemRecognizer`).
    var issue: String?

    /// The create in `project`: a new worktree on `branch` (or the daemon's own name), the root, or the project's default.
    /// The name is `name`, else the daemon's own from the prompt (sent empty: `createSession` never auto-names a session
    /// that comes with a name), else `branch`, else the first line of the prompt, else "Panel session". `autoName` unset is
    /// the project's setting, except with a `branch`, which then names the session.
    func params(in project: ProjectID, workItem: WorkItem? = nil) -> SessionCreateParams {
        let firstLine = prompt?.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first
            .map { String($0.prefix(80)) }
        let namedFromPrompt = firstLine != nil && autoName ?? (branch == nil)
        let title = name ?? (namedFromPrompt ? "" : branch ?? firstLine ?? "Panel session")
        let workspace: WorkspaceRequest? = switch worktree {
        case false?: .root
        case true?: .newWorktree(branch: branch, baseRef: nil)
        case nil: branch.map { .newWorktree(branch: $0, baseRef: nil) }
        }
        return SessionCreateParams(
            projectID: project, name: title, workspace: workspace, prompt: prompt,
            autoName: autoName, provider: provider, workItem: workItem)
    }
}
