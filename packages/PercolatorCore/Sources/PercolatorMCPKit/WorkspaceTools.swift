import Foundation
import PercolatorClient
import PercolatorProtocol

/// The workspace tools (#67, ADR 0001): read and arrange this session's tabs and regions. The daemon allows its own
/// session only and never closes or moves agent/tasks tabs (`RequestHandler.toolMayApply`); the checks here give a clear
/// answer first and send nothing. Tabs are named by references (`WorkspaceTab`): `diff`, `files`, `settings`,
/// `agent:<id>`, `tasks:<id>`, `terminal:<id>`, `browser:<id>`, `simulator:<id>`, `preview:<id>`.
public enum WorkspaceTools {
    public static let all: [ToolDefinition] = [layout, open, close, move, reveal, region, rename, compact, report, plan, create, list, send, stop, archive, createAgent, closeAgent]

    /// The `tab` argument of close/move/reveal. Etiquette lives in `MCPServer.instructions`.
    static let tabProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string("A tab reference as workspace_layout lists it: diff, files, terminal:<id>, browser:<id>, agent:<id>, ..."),
    ])

    static let revealProperty: JSONValue = .object([
        "type": .string("boolean"),
        "description": .string("Show the tab to the person (select it, un-collapse its region; never moves their keyboard focus). Default true."),
    ])

    static let regionProperty: JSONValue = .object([
        "type": .string("string"),
        "enum": .array(LayoutRegion.allCases.map { .string($0.rawValue) }),
        "description": .string("main (replaces the conversation in view), bottom, or side (beside it). Only when the person asked for a place."),
    ])

    /// What `workspace_open` opens.
    enum Kind: String, CaseIterable {
        case diff, files, tasks, terminal, file
    }

    /// Longest preset name accepted (configured names are short).
    static let maxPresetLength = 200
    /// Longest `path` accepted, in bytes (`PATH_MAX`, as the daemon's touched paths).
    static let maxPathBytes = 4096
    /// Longest `session_rename` title accepted, in characters.
    static let maxSessionTitleLength = 200

    static let layout = ToolDefinition(
        name: "workspace_layout",
        description: """
            List this Percolator session's workspace: the main, bottom and side regions (collapsed or shown, size) and \
            their tabs, each as the reference the other workspace tools take (diff, files, terminal:<id>, browser:<id>, \
            simulator:<id>, preview:<id>, agent:<id>, tasks:<id>), with a hint; (you) marks your own conversation.
            """,
        inputSchema: SimulatorTools.schema([:])
    ) { arguments, context in
        _ = try Arguments(arguments, allowed: [])
        return ToolResult(text: WorkspaceTab.describe(try await context.session(), agent: context.agentID))
    }

    static let open = ToolDefinition(
        name: "workspace_open",
        description: """
            Open a tab in this Percolator session: diff (the session's changes), files (its workspace files), tasks (your \
            background tasks), terminal (a new shell, or a configured preset by name) or file (a preview of one file: \
            path, workspace-relative or absolute, e.g. a document, PDF or picture you wrote, even outside the workspace). \
            An open tab is reused (moved when region names another region; without region it stays). Leave region out \
            unless the person asked for a place: diff, files, tasks and file open side (a new file beside the session's \
            other file tabs, whatever region names), terminal bottom. Shows the tab to the person unless reveal is false. Answers the tab's reference.
            """,
        inputSchema: SimulatorTools.schema([
            "kind": .object([
                "type": .string("string"), "enum": .array(Kind.allCases.map { .string($0.rawValue) }), "description": .string("What to open."),
            ]),
            "path": .object([
                "type": .string("string"),
                "description": .string("file only (and required): the file to show, workspace-relative or absolute."),
            ]),
            "region": regionProperty,
            "preset": .object(["type": .string("string"), "description": .string("terminal only: the name of a configured terminal preset.")]),
            "reveal": revealProperty,
        ], required: ["kind"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["kind", "path", "region", "preset", "reveal"])
        let kind = try args.choice("kind", of: Kind.self)
        let path = try args.optionalString("path")
        let region = try args.optionalChoice("region", of: LayoutRegion.self)
        let preset = try args.optionalString("preset")
        let reveal = try args.optionalBool("reveal") ?? true
        if let preset {
            guard kind == .terminal else { throw ToolError("preset is only for kind terminal") }
            guard !preset.isEmpty, preset.count <= maxPresetLength else { throw ToolError("preset must be a terminal preset's name") }
        }
        if let path {
            guard kind == .file else { throw ToolError("path is only for kind file") }
            guard !path.isEmpty, path.utf8.count <= maxPathBytes, !path.contains(where: { $0 == "\0" || $0.isNewline }) else {
                throw ToolError("path must be a file's path, workspace-relative or absolute")
            }
        }
        if kind == .terminal { return try await openTerminal(preset: preset, region: region, reveal: reveal, context: context) }
        if kind == .file {
            guard let path else { throw ToolError("kind file needs path: the file to show") }
            return try await openFile(path, region: region, reveal: reveal, context: context)
        }
        let session = try await context.session()
        let surface: Surface
        switch kind {
        case .diff: surface = .diff
        case .files: surface = .files
        case .tasks: surface = .tasks(try ownAgent(in: session, context: context))
        case .terminal, .file: preconditionFailure("handled above")
        }
        let layout = session.effectiveLayout
        let existing = layout.region(of: surface)
        // A named region moves an open tab; else the one rule (#666): where it is, else the default (side).
        let target = region ?? layout.openingRegion(for: surface)
        var text: String
        if existing == target {
            text = "\(WorkspaceTab.reference(surface)) was already open in \(target.rawValue)"
        } else if let existing {
            // Moved like `workspace_move` (an emptied source collapses, a collapsed target shows); never a tasks tab.
            if case .tasks = surface {
                throw ToolError("\(WorkspaceTab.reference(surface)) is open in \(existing.rawValue): tasks tabs stay where the person put them")
            }
            _ = try await context.applyLayout(TabMove.ops(moving: surface, to: target, before: nil, in: layout))
            text = "Opened \(WorkspaceTab.reference(surface)) in \(target.rawValue)"
        } else {
            _ = try await context.applyLayout([.openTab(surface, in: target, at: nil)])
            text = "Opened \(WorkspaceTab.reference(surface)) in \(target.rawValue)"
        }
        if reveal { text += await revealNote(surface, context: context) }
        return ToolResult(text: text + ".")
    }

    static let close = ToolDefinition(
        name: "workspace_close",
        description: """
            Close a tab of this Percolator session by its reference. Closing a terminal ends its shell; closing a browser \
            tab removes it. A bottom or side region left without tabs collapses. Agent and tasks tabs can't be closed. \
            Don't close tabs the person is using without a reason.
            """,
        inputSchema: SimulatorTools.schema(["tab": tabProperty], required: ["tab"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["tab"])
        let session = try await context.session()
        let surface = try WorkspaceTab.parse(try args.string("tab"), in: session)
        try refuseAgentTabs(surface, "closed")
        switch surface {
        case .settings, .unknown: throw ToolError("\(WorkspaceTab.reference(surface)) is the person's: it can't be closed by a tool")
        default: break
        }
        let layout = session.effectiveLayout
        let emptied = TabClose.emptiedRegion(removing: surface, from: layout)
        var text = "Closed \(WorkspaceTab.reference(surface))"
        if case .terminal(let id) = surface {
            try await context.closeTerminal(id)
            if let emptied {
                do {
                    _ = try await context.applyLayout(TabClose.emptying(emptied))
                } catch {
                    return ToolResult(text: text + "; the empty \(emptied.rawValue) region stayed open (\(ToolResult.failure(error).text)).")
                }
            }
        } else {
            try await context.closeTab(surface, ops: TabClose.ops(closing: surface, in: layout))
        }
        if let emptied { text += " and collapsed the empty \(emptied.rawValue) region" }
        return ToolResult(text: text + ".")
    }

    static let move = ToolDefinition(
        name: "workspace_move",
        description: """
            Move a tab of this Percolator session to a region (main, bottom, side), at index (0 = first; default last). \
            A collapsed target region is shown; a bottom or side region left without tabs collapses. Agent and tasks tabs \
            can't be moved.
            """,
        inputSchema: SimulatorTools.schema([
            "tab": tabProperty, "region": regionProperty,
            "index": .object(["type": .string("integer"), "minimum": .number(0), "description": .string("Position in the region, 0 = first.")]),
        ], required: ["tab", "region"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["tab", "region", "index"])
        let raw = try args.string("tab")
        let region = try args.choice("region", of: LayoutRegion.self)
        let index = try args.integer("index", in: 0...maxIndex)
        let session = try await context.session()
        let surface = try WorkspaceTab.parse(raw, in: session)
        try refuseAgentTabs(surface, "moved")
        let layout = session.effectiveLayout
        // `index` is the tab's final position: counted without it (TabMove inserts before `before` once it is removed).
        let target = layout.surfaces(in: region).filter { $0 != surface }
        let before = index.flatMap { $0 < target.count ? target[$0] : nil }
        let ops = TabMove.ops(moving: surface, to: region, before: before, in: layout)
        guard !ops.isEmpty else { return ToolResult(text: "\(WorkspaceTab.reference(surface)) is already there.") }
        _ = try await context.applyLayout(ops)
        return ToolResult(text: "Moved \(WorkspaceTab.reference(surface)) to \(region.rawValue).")
    }

    static let reveal = ToolDefinition(
        name: "workspace_reveal",
        description: """
            Show a tab of this Percolator session to the person: every window showing the session selects it and its \
            region is un-collapsed; keyboard focus stays where it is. Use it when the person should look at something.
            """,
        inputSchema: SimulatorTools.schema(["tab": tabProperty], required: ["tab"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["tab"])
        let surface = try WorkspaceTab.parse(try args.string("tab"), in: try await context.session())
        try await context.reveal(surface)
        return ToolResult(text: "Revealed \(WorkspaceTab.reference(surface)).")
    }

    /// `session_rename` (#612): this session's title, through the person's own rename (`session.rename`, which also stops
    /// any automatic naming). Only for an explicit request from the person; no standing instruction mentions it.
    static let rename = ToolDefinition(
        name: "session_rename",
        description: """
            Rename this Percolator session (its title in the sidebar; the branch is left alone). Only when the person \
            asks you to rename the session; never on your own.
            """,
        inputSchema: SimulatorTools.schema([
            "title": .object(["type": .string("string"), "description": .string("The new title, one line.")]),
        ], required: ["title"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["title"])
        let title = try args.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= maxSessionTitleLength, !title.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw ToolError("title must be one non-empty line of at most \(maxSessionTitleLength) characters")
        }
        try await context.renameSession(title: title)
        return ToolResult(text: "Renamed this session to \"\(title)\".")
    }

    /// `session_report` (#698, ADR 0012): this session's outcome, shown on its sidebar row and as a notification. A `done`
    /// the daemon finds work left for (#1120) comes back as its warning, not an error: the agent reports `handoff` or confirms.
    static let report = ToolDefinition(
        name: "session_report",
        description: """
            Tell the person how this session's work ended up: `done` (finished, nothing left for them), `handoff` (your part \
            is finished and the person takes the next step: "run /ptr:done", "review the diff and commit", "try it on a \
            device"; the summary names that step), `blocked` (stuck, needs them or something external) or `failed` (gave \
            up). When you finish the work you were asked to do (delivered, merged, pushed or answered, waiting for nothing), \
            call `session_report` as your last step (also after a command or skill that ends with its own written report), \
            `done` with your final message's gist; when you end by handing the \
            next step to the person, `handoff`; when you can't go on, `blocked` or `failed`. Report not after every turn: a \
            reply that asks, proposes or waits for the person needs no report. A `done` while the checkout still holds \
            uncommitted changes or commits on neither the base branch nor a remote is not stored: the answer says what is \
            left; report `handoff`, or `done` again with `confirm` true when ending with that work left is intended. A report \
            replaces the ordinary "finished" notification for this turn and clears when the next turn starts. When this \
            session was started by another one, or another agent added you to this session, this is also how it hears the outcome: `session_report` is the \
            completion channel, and you need no `session_send` for it. `summary` is one line (at most \(SessionOutcome.maxSummaryLength) characters).
            """,
        inputSchema: SimulatorTools.schema([
            "state": .object([
                "type": .string("string"), "enum": .array(SessionOutcomeState.allCases.map { .string($0.rawValue) }),
                "description": .string("done, handoff, blocked or failed."),
            ]),
            "summary": .object([
                "type": .string("string"), "description": .string("One line saying what was done, the person's next step, or what blocks it."),
            ]),
            "confirm": .object([
                "type": .string("boolean"),
                "description": .string("Store `done` even though the checkout still holds uncommitted or unlanded work."),
            ]),
        ], required: ["state", "summary"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["state", "summary", "confirm"])
        let state = try args.choice("state", of: SessionOutcomeState.self)
        let summary = try args.string("summary").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !summary.isEmpty, summary.count <= SessionOutcome.maxSummaryLength else {
            throw ToolError("summary must be one non-empty line of at most \(SessionOutcome.maxSummaryLength) characters")
        }
        let confirm = try args.optionalBool("confirm") ?? false
        switch try await context.reportSession(state: state, summary: summary, confirm: confirm) {
        case .stored:
            return ToolResult(text: "Reported this session as \(state.rawValue): \"\(summary)\".")
        case let .unconfirmed(message):
            return ToolResult(text: "Not reported yet: \(message)")
        }
    }

    /// `session_plan` (#1069, ADR 0032): the sessions this agent will start, for one approval.
    static let plan = ToolDefinition(
        name: "session_plan",
        description: """
            Before starting more than one session with session_create, or adding more than one agent with agent_create, declare them here: the person approves the whole plan \
            once instead of one card each. `summary` is one line saying what the sessions are for; `sessions` lists each \
            one's `title` and `purpose` (one line each), and its `provider`, `model`, `project_root` or `project` if it won't \
            use the defaults (`project`: another project added on this host, by id or name as session_list lists it); `agent: true` declares an agent in this \
            session, sharing its checkout, instead of a session; `mode` \
            says whether you will run them in `parallel` or `sequential` (one at a time). The answer comes at once: approved \
            (the person's settings allow plans) or waiting for the person, who answers in a later turn of yours. Once approved, \
            each session_create matching an unstarted entry (same project, provider, model and workspace), or agent_create (same \
            provider and model), starts at once. A new plan replaces what is left of the last one. Declare only what you mean to \
            start, and as sessions only standalone work (see session_create).
            """,
        inputSchema: SimulatorTools.schema([
            "summary": .object(["type": .string("string"), "description": .string("One line: what the sessions are for.")]),
            "mode": .object([
                "type": .string("string"), "enum": .array([.string("parallel"), .string("sequential")]),
                "description": .string("parallel (all at once) or sequential (one at a time)."),
            ]),
            "sessions": .object([
                "type": .string("array"),
                "description": .string("The sessions you will start, 1...\(SpawnPlan.maxItems)."),
                "items": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": .object(["type": .string("string"), "description": .string("Short name, e.g. the issue it works on.")]),
                        "purpose": .object(["type": .string("string"), "description": .string("One line: what it will do.")]),
                        "provider": .object(["type": .string("string"), "description": .string("Agent provider id, if not this session's.")]),
                        "model": .object(["type": .string("string"), "description": .string("Model, if not the host default.")]),
                        "project_root": .object(["type": .string("boolean"), "description": .string("Works in the project root, no new worktree.")]),
                        "project": .object([
                            "type": .string("string"), "description": .string("Another project on this host, by id or name as session_list lists it."),
                        ]),
                        "agent": .object([
                            "type": .string("boolean"), "description": .string("An agent in this session (agent_create), not a session of its own."),
                        ]),
                    ]),
                    "required": .array([.string("title"), .string("purpose")]),
                ]),
            ]),
        ], required: ["summary", "mode", "sessions"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["summary", "mode", "sessions"])
        let summary = try args.string("summary").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard summary.count <= SpawnPlan.maxSummaryLength else { throw ToolError("summary must be at most \(SpawnPlan.maxSummaryLength) characters") }
        guard let mode = SpawnPlanMode(rawValue: try args.string("mode")) else { throw ToolError("mode must be parallel or sequential") }
        guard let entries = args.values["sessions"]?.arrayValue, (1...SpawnPlan.maxItems).contains(entries.count) else {
            throw ToolError("sessions must list 1...\(SpawnPlan.maxItems) sessions")
        }
        let drafts = try entries.map { entry -> (SpawnPlanDraftItem, String?) in
            let item = try Arguments(entry, allowed: ["title", "purpose", "provider", "model", "project_root", "project", "agent"])
            let title = try item.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw ToolError("every session needs a title") }
            func short(_ name: String) throws -> String? {
                guard let value = try item.optionalString(name)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
                guard value.utf8.count <= 256, !value.contains(where: \.isNewline) else { throw ToolError("\(name) must be one short line") }
                return value
            }
            let asAgent = try item.optionalBool("agent") == true
            let projectRoot = try item.optionalBool("project_root"), project = try short("project")
            guard !asAgent || (projectRoot == nil && project == nil) else {
                throw ToolError("an agent works in this session's checkout: leave out project and project_root")
            }
            return (SpawnPlanDraftItem(
                title: title, purpose: try item.string("purpose"), provider: try short("provider").map { ProviderID(rawValue: $0) },
                model: try short("model"), projectRoot: projectRoot, asAgent: asAgent ? true : nil
            ), project)
        }
        // One list for every named project, and only when one is named.
        let projects = drafts.contains { $0.1 != nil } ? try await context.listSessions().projects : nil
        let items = try drafts.map { draft, name -> SpawnPlanDraftItem in
            var draft = draft
            if let name { draft.projectID = try ProjectChoice.resolve(name, in: projects) }
            return draft
        }
        let plan = try await context.planSessions(summary: summary, mode: mode, items: items)
        let agents = plan.items.count(where: \.isAgent), sessions = plan.items.count - agents
        var counts: [String] = []
        if sessions > 0 { counts.append("\(sessions) session\(sessions == 1 ? "" : "s")") }
        if agents > 0 { counts.append("\(agents) agent\(agents == 1 ? "" : "s")") }
        let count = counts.joined(separator: " and ")
        if plan.state == .approved {
            let how = agents == 0 ? "session_create" : sessions == 0 ? "agent_create" : "session_create or agent_create"
            return ToolResult(text: "Plan approved (\(count)): the person's settings allow it. Start each with \(how).")
        }
        return ToolResult(text: "Plan of \(count) is waiting for the person; you'll hear their answer in a later turn. Carry on with other work meanwhile.")
    }

    /// `session_create` (#699, ADR 0012; ADR 0032): a child session for separate work, covered by an approved plan or the person's answer.
    static let create = ToolDefinition(
        name: "session_create",
        description: """
            Start a new session for separate work: its own agent and, unless `project_root`, its own worktree and branch, never \
            yours. Use it only for \
            work that stands on its own: it can be finished, checked and landed by itself (its own issue or fix), like an \
            unrelated bug you found or an independent part of a bigger job. Its result comes back as its own branch or commit, \
            never as edits to your files. To spread work on your current branch (parallel edits, research, review), use your own \
            sub-agents, which share your checkout, or agent_create for another provider's agent or one the person can follow in a tab of its own. Starting several? Declare them first with session_plan. The person decides: a \
            session your approved plan covers (same project, provider, model and workspace) starts at once; otherwise the request waits \
            for the person and the answer comes in a later turn of yours (the call itself never waits). Don't use it for work \
            that belongs in this session. `prompt` is the new agent's whole task, written so it needs no other context. A session \
            made this way can't create sessions itself (it can add agents), and only a limited number may be unfinished at once. `base` is the branch to start \
            from (default: the project's default branch), `project_root: true` works in the project folder instead of a new \
            worktree, `provider` picks another agent (default: this session's), `project` starts it in another project added on this \
            host, by id or name as session_list lists it (default: this session's project; `base` is that project's branch). `model` and `effort` choose the new agent's model and \
            effort (e.g. a cheaper model for routine work, a stronger one for design); omitted, the child starts on the host \
            default, not this session's model. An unknown value is refused. `completion` is what you want \
            back when it is done (a PR number, a verdict): the child puts it in its `session_report`, which reaches you without any \
            `session_send`; ask for it here, not in a later message. The answer names the new session.
            """,
        inputSchema: SimulatorTools.schema([
            "prompt": .object(["type": .string("string"), "description": .string("The task for the new session's agent.")]),
            "base": .object(["type": .string("string"), "description": .string("Branch to start the worktree from.")]),
            "project_root": .object(["type": .string("boolean"), "description": .string("Work in the project root, no new worktree.")]),
            "provider": .object(["type": .string("string"), "description": .string("Agent provider id, e.g. claude or codex.")]),
            "model": .object(["type": .string("string"), "description": .string("Model for the new agent (default: the host default, not this session's).")]),
            "effort": .object(["type": .string("string"), "description": .string("Effort level for the new agent, as the provider lists them, e.g. low, medium, high.")]),
            "completion": .object([
                "type": .string("string"),
                "description": .string("What you want back when it is done (e.g. the PR number). It goes in its session_report."),
            ]),
            "project": .object(["type": .string("string"), "description": .string("Another project on this host, by id or name as session_list lists it.")]),
        ], required: ["prompt"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["prompt", "base", "project_root", "provider", "model", "effort", "completion", "project"])
        let prompt = try spawnPrompt(args), completion = try spawnCompletion(args)
        func oneLine(_ name: String) throws -> String? { try WorkspaceTools.oneLine(name, args) }
        var project: ProjectID?
        if let name = try oneLine("project") { project = try ProjectChoice.resolve(name, in: try await context.listSessions().projects) }
        let spawned = try await context.spawnSession(
            prompt: prompt, base: try oneLine("base"), projectRoot: try args.optionalBool("project_root"), provider: try oneLine("provider"),
            model: try oneLine("model"), effort: try oneLine("effort"),
            completion: completion, project: project
        )
        switch spawned {
        case let .created(id, name):
            return ToolResult(text: "Created session \(id) \"\(SimulatorFormat.sanitized(name, max: 200))\"; its agent is working on the prompt.")
        case .pending:
            return ToolResult(text: "Waiting for the person to allow this session; you'll hear their answer (and the new session's id) in a later turn. Carry on meanwhile.")
        }
    }

    /// `prompt` of `session_create` and `agent_create`.
    private static func spawnPrompt(_ args: Arguments) throws -> String {
        let prompt = try args.string("prompt").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.utf8.count <= SessionSpawnParams.maxPromptBytes else {
            throw ToolError("prompt must be 1...\(SessionSpawnParams.maxPromptBytes) bytes")
        }
        return prompt
    }

    /// Their `completion`; blank is none.
    private static func spawnCompletion(_ args: Arguments) throws -> String? {
        guard let trimmed = try args.optionalString("completion")?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard trimmed.utf8.count <= SessionSpawnParams.maxCompletionBytes else {
            throw ToolError("completion must be at most \(SessionSpawnParams.maxCompletionBytes) bytes")
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    /// An optional one-line argument; blank is none.
    private static func oneLine(_ name: String, _ args: Arguments) throws -> String? {
        guard let trimmed = try args.optionalString(name)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard trimmed.utf8.count <= 256, !trimmed.contains(where: { $0.isNewline || $0.asciiValue.map { $0 < 32 } == true }) else {
            throw ToolError("\(name) must be one short line")
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    /// `agent_create` (#1454, ADR 0056): an agent in this session, under `session_create`'s plan, policy and cap.
    static let createAgent = ToolDefinition(
        name: "agent_create",
        description: """
            Add an agent to this session: it works beside you in this same checkout, in a tab of its own where the person can \
            follow and prompt it. Use it whenever you need another provider's agent (a review, or something only it can do, such as \
            Codex generating images), never that provider's CLI (`codex exec`, `claude -p`) from the shell, where the person can't \
            follow, steer or approve it; and for work on what is here that deserves its own conversation (a long investigation \
            while you go on). For short helpers of your own provider use your own sub-agents, and for work that \
            lands by itself session_create. You both edit the same files: split the work so you don't touch the same ones. \
            The person decides: an agent your approved plan covers (session_plan with `agent: true`; same provider and model) \
            starts at once; otherwise the request waits for the person and the answer comes in a later turn of yours (the call \
            itself never waits). `prompt` is its whole task, written so it needs no other context: it knows nothing of your \
            conversation. Nothing can be attached: give files and pictures as paths in `prompt`, and say where in the checkout to save \
            results. `name` says in 2 to 4 words what it is for ("Image generation"): the person tells the tabs apart by it. `provider` picks another agent (default: yours); `model` and `effort` default to the host's, not \
            yours; its permissions are never looser than yours. `completion` is what you want back when it is done: it puts it \
            in its `session_report`, which reaches you. You also hear when it needs the person or crashes; to tell it more use \
            `session_send` with its `agent` id, and `agent_close` when you are done with it. It can't add agents or create \
            sessions itself. Added agents and child sessions share one limit on how many may be unfinished at once \
            (\(LiveChildrenCap.defaultValue) unless the person changed it).
            """,
        inputSchema: SimulatorTools.schema([
            "prompt": .object(["type": .string("string"), "description": .string("The task for the new agent.")]),
            "name": .object(["type": .string("string"), "description": .string("What the agent is for, in 2 to 4 words, e.g. Image generation: its tab's name (default: made from the prompt).")]),
            "provider": .object(["type": .string("string"), "description": .string("Agent provider id, e.g. claude or codex (default: yours).")]),
            "model": .object(["type": .string("string"), "description": .string("Model for the new agent (default: the host default, not yours).")]),
            "effort": .object(["type": .string("string"), "description": .string("Effort level for the new agent, as the provider lists them, e.g. low, medium, high.")]),
            "completion": .object([
                "type": .string("string"),
                "description": .string("What you want back when it is done (e.g. the findings). It goes in its session_report."),
            ]),
        ], required: ["prompt"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["prompt", "name", "provider", "model", "effort", "completion"])
        let added = try await context.addAgent(
            prompt: try spawnPrompt(args), name: try oneLine("name", args), provider: try oneLine("provider", args),
            model: try oneLine("model", args), effort: try oneLine("effort", args), completion: try spawnCompletion(args))
        switch added {
        case let .created(id, name, problem):
            let named = name.map { " \"\(SimulatorFormat.sanitized($0, max: 200))\"" } ?? ""
            if let problem {
                return ToolResult(text: "Added agent \(id)\(named), but its prompt didn't start: \(SimulatorFormat.sanitized(problem, max: 400)). Send it the task with session_send, or close it with agent_close.")
            }
            return ToolResult(text: "Added agent \(id)\(named) to this session; it is working on the prompt.")
        case .pending:
            return ToolResult(text: "Waiting for the person to allow this agent; you'll hear their answer (and the new agent's id) in a later turn. Carry on meanwhile.")
        }
    }

    /// `agent_close` (#1454): closes an agent this one added.
    static let closeAgent = ToolDefinition(
        name: "agent_close",
        description: """
            Close an agent you added to this session with agent_create (find ids with `session_list`); never another one. \
            Refused while it works, unless `stop_work` is true, which stops it. The person can reopen it.
            """,
        inputSchema: SimulatorTools.schema([
            "agent": .object(["type": .string("string"), "description": .string("The agent's id as session_list shows it (host:local).")]),
            "stop_work": .object(["type": .string("boolean"), "description": .string("Close it even while it works, stopping it.")]),
        ], required: ["agent"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["agent", "stop_work"])
        let agent = try agentReference(args.string("agent"))
        do {
            try await context.closeAgent(agent, stopWork: try args.optionalBool("stop_work") ?? false)
        } catch let error as ToolError where error.code == .workRunning {
            throw ToolError("\(agent) is still working: wait for its report, or close it with `stop_work: true`", code: .workRunning)
        }
        return ToolResult(text: "Closed \(agent).")
    }

    private static func agentReference(_ raw: String) throws -> String {
        let agent = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgentID(string: agent) != nil else { throw ToolError("agent must be an agent id as session_list shows it (host:local)") }
        return agent
    }

    /// `session_list`'s lines for the agents of `digest`: always this session's (the one holding the caller), another's when
    /// it has several.
    private static func agentLines(_ digest: SessionDigest) -> [String] {
        guard let agents = digest.agents, agents.count > 1 || agents.contains(where: { $0.isCaller == true }) else { return [] }
        return agents.map { agent in
            var line = "  agent \(agent.id) \"\(SimulatorFormat.sanitized(agent.name ?? agent.provider.rawValue, max: 120))\" (\(SimulatorFormat.sanitized(agent.provider.rawValue, max: 32))) [\(agent.turn == nil ? "idle" : "working")]"
            if agent.isCaller == true { line += " (you)" }
            if agent.isAddedByCaller == true { line += " (added by you)" }
            if let outcome = agent.outcome { line += " reported \(outcome.state.rawValue): \(SimulatorFormat.sanitized(outcome.summary, max: SessionOutcome.maxSummaryLength))" }
            return line
        }
    }

    /// `session_list` (#701, ADR 0012): the live sessions on this host, as metadata.
    static let list = ToolDefinition(
        name: "session_list",
        description: """
            List every live session on this host: id, name, project, status and outcome (what it reported). For sessions you \
            started, also their git state. Under this session (marked "this session"), and any other with several, its agents: \
            who shares your checkout. Metadata only: you can't read another conversation. Use it to find the \
            `session` and `agent` ids for `session_send` and `agent_close`. Also lists every project on this host, which session_create and session_plan \
            take as `project` to start a session in another project.
            """,
        inputSchema: SimulatorTools.schema([:], required: [])
    ) { arguments, context in
        _ = try Arguments(arguments, allowed: [])
        let digests = try await context.listSessions()
        let sessions = digests.sessions
        var projectLines: [String] = []
        if let projects = digests.projects, !projects.isEmpty {
            projectLines = ["Projects on this host:"] + projects.map { "\($0.id) \"\(SimulatorFormat.sanitized($0.name, max: 120))\"" }
        }
        guard !sessions.isEmpty else { return ToolResult(text: (["No live sessions."] + projectLines).joined(separator: "\n")) }
        let lines = sessions.map { digest -> String in
            var line = "\(digest.id) \"\(SimulatorFormat.sanitized(digest.name, max: 120))\" in project \"\(SimulatorFormat.sanitized(digest.projectName, max: 120))\" [\(digest.status.rawValue)]"
            if digest.agents?.contains(where: { $0.isCaller == true }) == true { line += " (this session)" }
            if digest.isChild == true { line += " (your child)" }
            if digest.model != nil || digest.effort != nil {
                line += " (" + [digest.model.map { "model \(SimulatorFormat.sanitized($0, max: 128))" }, digest.effort.map { "effort \(SimulatorFormat.sanitized($0, max: 32))" }]
                    .compactMap { $0 }.joined(separator: ", ") + ")"
            }
            if let outcome = digest.outcome { line += " reported \(outcome.state.rawValue): \(SimulatorFormat.sanitized(outcome.summary, max: SessionOutcome.maxSummaryLength))" }
            if let git = digest.git {
                line += " git: \(git.branch ?? "detached"), +\(git.additions) -\(git.deletions), \(git.dirtyFiles) changed, ahead \(git.ahead) behind \(git.behind)"
            }
            return ([line] + agentLines(digest)).joined(separator: "\n")
        }
        return ToolResult(text: (lines + projectLines).joined(separator: "\n"))
    }

    /// `session_send` (#701, ADR 0012; framing ADR 0043): a message to another live session on this host.
    static let send = ToolDefinition(
        name: "session_send",
        description: """
            Send a message to another live session on this host, or to another agent of your own session (find ids with \
            `session_list`). `agent` alone names one in this session; `session` alone reaches the agent the person last prompted \
            there, both together one agent of it. It arrives as a turn labelled \
            with your session's name and project (or your agent's name), as work the person delegated through you (never as the person's own \
            words): the recipient acts on it within its project and permissions. If it is busy it waits until its turn \
            ends. Each message costs the recipient \
            a turn: send one only when it moves the work forward, never just to acknowledge, thank or agree. Write it so it \
            needs no other context. The answer says whether it was delivered or queued.
            """,
        inputSchema: SimulatorTools.schema([
            "session": .object(["type": .string("string"), "description": .string("The recipient session's id as session_list shows it (host:local); omitted: this session.")]),
            "agent": .object(["type": .string("string"), "description": .string("One agent's id as session_list shows it (host:local); required inside this session.")]),
            "text": .object(["type": .string("string"), "description": .string("The message.")]),
        ], required: ["text"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["session", "agent", "text"])
        let session = try args.optionalString("session")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = try args.optionalString("agent").map(agentReference)
        guard session != nil || agent != nil else { throw ToolError("name the recipient: session, agent or both, as session_list shows them") }
        guard session.map({ SessionID(string: $0) != nil }) ?? true else { throw ToolError("session must be a session id as session_list shows it (host:local)") }
        let text = try args.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= SessionSendParams.maxTextBytes else {
            throw ToolError("text must be 1...\(SessionSendParams.maxTextBytes) bytes")
        }
        let sent = try await context.sendSession(to: session, agent: agent, text: text)
        let recipient = agent ?? session ?? ""
        switch sent.status {
        case .delivered: return ToolResult(text: "Delivered to \(recipient): \(agent == nil ? "its agent" : "it") is working on it.")
        case .queued: return ToolResult(text: "Queued for \(recipient): it is busy and gets the message when its turn ends.")
        // `held`: only a daemon from before ADR 0062 answers it, and this tool ships with its daemon.
        case .held, .unknown: return ToolResult(text: "Sent to \(recipient).")
        }
    }

    /// `session_stop` (#702, ADR 0012): interrupts a child session's turn.
    static let stop = ToolDefinition(
        name: "session_stop",
        description: "Interrupt the turn of a session you created (find ids with `session_list`); only your own children. It stays open and can be prompted again.",
        inputSchema: SimulatorTools.schema([
            "session": .object(["type": .string("string"), "description": .string("The child's id as session_list shows it (host:local).")]),
        ], required: ["session"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["session"])
        let session = try args.string("session").trimmingCharacters(in: .whitespacesAndNewlines)
        guard SessionID(string: session) != nil else { throw ToolError("session must be a session id as session_list shows it (host:local)") }
        try await context.stopSession(session)
        return ToolResult(text: "Stopped \(session).")
    }

    /// `session_archive` (#702, ADR 0012): archives a child session.
    static let archive = ToolDefinition(
        name: "session_archive",
        description: """
            Archive a session you created (find ids with `session_list`); only your own children. Its worktree is removed only \
            when it has no uncommitted changes and its branch is merged (or has no commits); otherwise the session is archived \
            and the worktree kept, and the answer says why. Never forced: a running child must be stopped first with \
            `session_stop`.
            """,
        inputSchema: SimulatorTools.schema([
            "session": .object(["type": .string("string"), "description": .string("The child's id as session_list shows it (host:local).")]),
        ], required: ["session"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["session"])
        let session = try args.string("session").trimmingCharacters(in: .whitespacesAndNewlines)
        guard SessionID(string: session) != nil else { throw ToolError("session must be a session id as session_list shows it (host:local)") }
        let archived = try await context.archiveSession(session)
        if let kept = archived.worktreeKept {
            return ToolResult(text: "Archived \(session). Its worktree was kept: \(SimulatorFormat.sanitized(kept, max: 400)).")
        }
        return ToolResult(text: "Archived \(session); its worktree (if it had one) was removed.")
    }

    /// Longest `session_compact` `focus` accepted, in characters.
    static let maxCompactFocusLength = AgentCompactParams.maxFocusLength

    /// `session_compact` (#905): queues a compaction of this agent's own conversation for when the turn ends. The answer
    /// says what the context holds, so the agent can also use it to read its size (`min_tokens` skips a small one).
    static let compact = ToolDefinition(
        name: "session_compact",
        description: """
            Compact your own conversation at a natural boundary (a plan is agreed, tests pass, a phase is done) when the \
            context is large, so every later turn re-reads less. The compaction runs when your current turn ends, never \
            mid-turn: end your turn after calling it. Finish small remaining work (a quick answer, a short command) in this turn \
            first: that is cheaper than a turn of its own. Substantial work, or work that should run on the smaller \
            context, goes in `next`, which is required: you are prompted with it right after the compaction. Pass an \
            empty string when nothing is left or you are waiting for the person (a finished job, a question): nothing \
            follows and you stay idle. Pass `focus` (what \
            the summary must keep: the plan, the failing test, the files touched) and `min_tokens` (compact only when \
            the context holds at least that many tokens; the answer always says how many it holds).
            """,
        inputSchema: SimulatorTools.schema([
            "focus": .object(["type": .string("string"), "description": .string("What the summary must keep.")]),
            "min_tokens": .object([
                "type": .string("integer"), "minimum": .number(0),
                "description": .string("Compact only when the context holds at least this many tokens."),
            ]),
            "next": .object([
                "type": .string("string"),
                "description": .string("What you will do once compacted; you are prompted with it. Empty when nothing is left to do."),
            ]),
        ], required: ["next"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["focus", "min_tokens", "next"])
        let next = try args.string("next").trimmingCharacters(in: .whitespacesAndNewlines)
        if next.count > AgentCompactParams.maxNextLength {
            throw ToolError("next must be at most \(AgentCompactParams.maxNextLength) characters")
        }
        let focus = try args.optionalString("focus")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let focus, focus.count > maxCompactFocusLength {
            throw ToolError("focus must be at most \(maxCompactFocusLength) characters")
        }
        let minTokens = try args.integer("min_tokens", in: 0...100_000_000)
        let result = try await context.compactSession(
            focus: focus?.isEmpty == true ? nil : focus, minTokens: minTokens, next: next.isEmpty ? nil : next)
        let size = result.contextTokens.map { "about \(TokenCountText.compact($0)) tokens" } ?? "an unknown number of tokens"
        switch (result.queued, result.skipped) {
        case (true, _):
            let after = !next.isEmpty ? "then you are prompted with your `next`" : "then you stay idle: nothing more is prompted"
            return ToolResult(text: "Compaction queued; it runs when this turn ends, \(after). The context holds \(size).")
        case (false, .small?):
            return ToolResult(text: "Not compacted: the context holds \(size), below min_tokens.")
        case (false, _):
            return ToolResult(text: "A compaction is already queued. The context holds \(size).")
        }
    }

    static let region = ToolDefinition(
        name: "workspace_region",
        description: """
            Collapse or show this Percolator session's bottom or side region, and/or set its size (fraction of the \
            window's height for bottom, width for side, 0.1 to 0.8). At least one of collapsed and fraction.
            """,
        inputSchema: SimulatorTools.schema([
            "region": .object(["type": .string("string"), "enum": .array([.string("bottom"), .string("side")]), "description": .string("bottom or side.")]),
            "collapsed": .object(["type": .string("boolean"), "description": .string("true hides the region, false shows it.")]),
            "fraction": .object([
                "type": .string("number"), "minimum": .number(SessionLayout.fractionRange.lowerBound),
                "maximum": .number(SessionLayout.fractionRange.upperBound), "description": .string("The region's size."),
            ]),
        ], required: ["region"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["region", "collapsed", "fraction"])
        let region = try args.choice("region", of: LayoutRegion.self)
        guard region != .main else { throw ToolError("region must be bottom or side (main always shows)") }
        let collapsed = try args.optionalBool("collapsed")
        let fraction = try args.number("fraction", in: SessionLayout.fractionRange)
        var ops: [LayoutOp] = []
        if let fraction { ops.append(.setFraction(region, fraction)) }
        if let collapsed { ops.append(.setCollapsed(region, collapsed)) }
        guard !ops.isEmpty else { throw ToolError("workspace_region needs collapsed, fraction, or both") }
        let layout = try await context.applyLayout(ops).effectiveLayout
        return ToolResult(text: "The \(region.rawValue) region: \(WorkspaceTab.state(of: region, in: layout)).")
    }

    /// Highest `index` accepted (`LayoutApplyParams` and real layouts stay far below).
    static let maxIndex = 1000

    /// `terminal.open`, then a `TabMove` when `region` isn't bottom (where the daemon puts it), then the reveal.
    private static func openTerminal(preset: String?, region: LayoutRegion?, reveal: Bool, context: any ToolContext) async throws -> ToolResult {
        let info = try await context.openTerminal(preset: preset)
        let surface = Surface.terminal(info.id)
        var text = "Opened \(WorkspaceTab.reference(surface)) (terminal \"\(SimulatorFormat.sanitized(info.name, max: 60))\")"
        if let region, region != .bottom {
            do {
                // The context waited for the new tab to reach its cached session (`DaemonSession.openTerminal`); a cache
                // still without it sends the bare move.
                let layout = try await context.session().effectiveLayout
                let ops = TabMove.ops(moving: surface, to: region, before: nil, in: layout)
                _ = try await context.applyLayout(ops.isEmpty ? [.moveTab(surface, to: region, at: nil)] : ops)
                text += " in \(region.rawValue)"
            } catch {
                return ToolResult(text: text + " in bottom; moving it to \(region.rawValue) failed: \(ToolResult.failure(error).text)")
            }
        } else {
            text += " in bottom"
        }
        if reveal { text += await revealNote(surface, context: context) }
        return ToolResult(text: text + ".")
    }

    /// `preview.open` (#478): the daemon checks the read scope (this call touches `path`) and answers the file's one tab,
    /// new where `SessionLayout.openingRegion` puts it (#666: beside its siblings, else `region`, else side) or the existing
    /// one where it is; only an existing tab elsewhere than a named `region` is then moved like `workspace_move` (a failed
    /// move is a note). The archived check is `session()`'s.
    private static func openFile(_ path: String, region: LayoutRegion?, reveal: Bool, context: any ToolContext) async throws -> ToolResult {
        let current = try await context.session()
        let before = current.effectiveLayout
        // #666: a new tab joins the session's open previews over a named region (an open one is moved below).
        let probe = Surface.preview(PreviewTabID(host: current.id.host, local: ""))
        let tab = try await context.openPreview(path: path, region: before.region(forAgentOpening: probe, named: region))
        let surface = Surface.preview(tab.id)
        let name = "\(WorkspaceTab.reference(surface)) (file \"\(SimulatorFormat.sanitized(tab.path, max: 200))\")"
        // The context waited for the tab to reach its cached session (`DaemonSession.openPreview`).
        let layout = try await context.session().effectiveLayout
        let placed = layout.region(of: surface) ?? before.openingRegion(for: surface, named: before.region(forAgentOpening: surface, named: region))
        var text: String
        let wasOpen = before.region(of: surface) != nil
        if wasOpen, let region, region != placed {
            do {
                let ops = TabMove.ops(moving: surface, to: region, before: nil, in: layout)
                _ = try await context.applyLayout(ops.isEmpty ? [.moveTab(surface, to: region, at: nil)] : ops)
            } catch {
                return ToolResult(text: "\(name) is open in \(placed.rawValue); moving it to \(region.rawValue) failed: \(ToolResult.failure(error).text)")
            }
            text = "Opened \(name) in \(region.rawValue)"
        } else if wasOpen {
            text = "\(name) was already open in \(placed.rawValue)"
        } else {
            text = "Opened \(name) in \(placed.rawValue)"
        }
        if reveal { text += await revealNote(surface, context: context) }
        return ToolResult(text: text + ".")
    }

    /// The calling agent (`PERCOLATOR_MCP_AGENT`): the daemon opens no other agent's tasks, so none is guessed.
    private static func ownAgent(in session: Session, context: any ToolContext) throws -> AgentID {
        guard let agent = context.agentID else {
            throw ToolError("Can't tell whose tasks to open: this server was launched without PERCOLATOR_MCP_AGENT")
        }
        guard session.agents.contains(where: { $0.id == agent }) else {
            throw ToolError("Can't open tasks:\(agent.local): that agent isn't in this session")
        }
        return agent
    }

    private static func refuseAgentTabs(_ surface: Surface, _ verb: String) throws {
        switch surface {
        case .agent, .tasks: throw ToolError("\(WorkspaceTab.reference(surface)) can't be \(verb): agent and tasks tabs stay where the person put them")
        default: return
        }
    }

    /// Reveals `surface` after an open that succeeded: "" when shown, else a note (the open still counts).
    static func revealNote(_ surface: Surface, context: any ToolContext) async -> String {
        do {
            try await context.reveal(surface)
            return ""
        } catch is CancellationError {
            return "; it wasn't shown to the person (cancelled)"
        } catch {
            return "; it wasn't shown to the person (\(ToolResult.failure(error).text))"
        }
    }
}

/// Tab references (#67): `diff`, `files`, `settings`, `<kind>:<local id>` (or `<kind>:<host>:<local>`).
enum WorkspaceTab {
    /// Longest reference accepted.
    static let maxLength = 220

    static func reference(_ surface: Surface) -> String {
        switch surface {
        case .diff: "diff"
        case .files: "files"
        case .settings: "settings"
        case .agent(let id): "agent:\(id.local)"
        case .tasks(let id): "tasks:\(id.local)"
        case .terminal(let id): "terminal:\(id.local)"
        case .browser(let id): "browser:\(id.local)"
        case .simulator(let id): "simulator:\(id.local)"
        case .preview(let id): "preview:\(id.local)"
        case .panel(let id): "panel:\(id.local)"
        case .unknown(let kind, _, _): "unknown:\(SimulatorFormat.sanitized(kind, max: 40))"
        }
    }

    /// The surface `raw` names in `session`. Refused before anything is sent: a malformed reference, an id of another
    /// host, or a tab not open in the session's layout.
    static func parse(_ raw: String, in session: Session) throws -> Surface {
        let allowed = raw.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: ":")
        }
        guard !raw.isEmpty, raw.utf8.count <= maxLength, allowed, let surface = surface(raw, host: session.id.host) else {
            throw ToolError("tab must be a reference from workspace_layout (diff, files, terminal:<id>, browser:<id>, ...)")
        }
        guard session.effectiveLayout.region(of: surface) != nil else {
            throw ToolError("No tab \(reference(surface)) is open in this session: workspace_layout lists them")
        }
        return surface
    }

    private static func surface(_ raw: String, host: HostID) -> Surface? {
        switch raw {
        case "diff": return .diff
        case "files": return .files
        case "settings": return .settings
        default: break
        }
        guard let colon = raw.firstIndex(of: ":") else { return nil }
        let kind = raw[..<colon]
        let rest = String(raw[raw.index(after: colon)...])
        func id<Tag>() -> QualifiedID<Tag>? {
            guard !rest.isEmpty else { return nil }
            guard rest.contains(":") else { return QualifiedID(host: host, local: rest) }
            guard let full = QualifiedID<Tag>(string: rest), full.host == host, !full.local.contains(":") else { return nil }
            return full
        }
        switch kind {
        case "agent": return id().map(Surface.agent)
        case "tasks": return id().map(Surface.tasks)
        case "terminal": return id().map(Surface.terminal)
        case "browser": return id().map(Surface.browser)
        case "simulator": return id().map(Surface.simulator)
        case "preview": return id().map(Surface.preview)
        case "panel": return id().map(Surface.panel)
        default: return nil
        }
    }

    /// "collapsed, 30%" / "shown, 30%"; main is always shown and takes what the others leave.
    static func state(of region: LayoutRegion, in layout: SessionLayout) -> String {
        guard let fraction = layout.fraction(of: region) else { return "shown" }
        let percent = Int((fraction * 100).rounded())
        let dimension = region == .bottom ? "height" : "width"
        return "\(layout.isCollapsed(region) ? "collapsed" : "shown"), \(percent)% of the window's \(dimension)"
    }

    /// `workspace_layout`'s text: per region its state, then one line per tab (reference, hint).
    static func describe(_ session: Session, agent: AgentID?) -> String {
        let layout = session.effectiveLayout
        var lines: [String] = []
        for region in LayoutRegion.allCases {
            let tabs = layout.surfaces(in: region)
            lines.append("\(region.rawValue) (\(state(of: region, in: layout)))\(tabs.isEmpty ? ": no tabs" : ":")")
            for surface in tabs {
                let hint = self.hint(surface, in: session, agent: agent)
                lines.append("  \(reference(surface))\(hint.isEmpty ? "" : " - \(hint)")")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// A short description from daemon-owned fields; a page address (page-controlled) only after a fixed phrase, sanitized.
    private static func hint(_ surface: Surface, in session: Session, agent: AgentID?) -> String {
        switch surface {
        case .agent(let id):
            let provider = session.agents.first { $0.id == id }?.resolvedProvider.rawValue ?? "unknown"
            return "\(SimulatorFormat.sanitized(provider, max: 40)) conversation\(id == agent ? " (you)" : "")"
        case .tasks(let id):
            return "background tasks\(id == agent ? " (yours)" : "")"
        case .terminal(let id):
            guard let info = session.terminals.first(where: { $0.id == id }) else { return "terminal" }
            let exited = info.state == .exited ? ", exited" : ""
            return "terminal \"\(SimulatorFormat.sanitized(info.name, max: 60))\"\(exited)"
        case .browser(let id):
            guard let tab = session.browserTabs?.first(where: { $0.id == id }), !tab.url.isEmpty else { return "browser, blank page" }
            return "browser, page address \"\(SimulatorFormat.sanitized(tab.url, max: 200))\""
        case .simulator(let id):
            guard let udid = session.simulatorTabs?.first(where: { $0.id == id })?.udid else { return "simulator, no device chosen" }
            return "simulator \(SimulatorFormat.sanitized(udid, max: 64))"
        case .preview(let id):
            guard let path = session.previewTabs?.first(where: { $0.id == id })?.path else { return "file preview" }
            return "file preview of \"\(SimulatorFormat.sanitized(path, max: 200))\""
        case .panel(let id):
            guard let name = session.panelTabs?.first(where: { $0.id == id })?.panel else { return "panel" }
            return "panel \"\(SimulatorFormat.sanitized(name, max: 128))\""
        case .diff: return "the session's changes"
        case .files: return "the session's files"
        case .settings: return "session settings (the person's)"
        case .unknown: return "a tab this tool doesn't know"
        }
    }
}

/// `project` as an agent names it on `session_create`/`session_plan` (#1132, ADR 0034): an exact project id first, else a
/// case-insensitive name, from `session.list`'s projects. Unknown or ambiguous -> a tool error naming the choices.
enum ProjectChoice {
    static func resolve(_ name: String, in projects: [ProjectDigest]?) throws -> ProjectID {
        guard let projects else { throw ToolError("This Percolator can't list its projects, so a session can't start in another project") }
        if let exact = projects.first(where: { $0.id.description == name }) { return exact.id }
        let named = projects.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        if named.count == 1 { return named[0].id }
        let quoted = SimulatorFormat.sanitized(name, max: 120)
        if named.isEmpty {
            throw ToolError("No project \"\(quoted)\" on this host. Projects: \(describe(projects))")
        }
        throw ToolError("More than one project is called \"\(quoted)\": \(describe(named)). Name one by its id")
    }

    private static func describe(_ projects: [ProjectDigest]) -> String {
        projects.isEmpty ? "none" : projects.map { "\(SimulatorFormat.sanitized($0.name, max: 120)) (\($0.id))" }.joined(separator: ", ")
    }
}
