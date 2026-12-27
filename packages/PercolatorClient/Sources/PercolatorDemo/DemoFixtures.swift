import Foundation
import PercolatorClient
import PercolatorProtocol

/// The demo host's state, made from the shared demo world (#1183): its groups and tinted projects, every session with its
/// turn as the iOS demo shows it. A turn with `steps` is mid-turn (the steps before its last `Bash` run, that one still
/// running); `reply` alone is done (unread when the world says so); `approval`/`question` waits on the person.
struct DemoFixtures {
    static let hostID = HostID(rawValue: "demo")

    let world: DemoWorld
    let host: HostID
    let now: Date

    init(world: DemoWorld = .bundled, host: HostID, now: Date) {
        self.world = world
        self.host = host
        self.now = now
    }

    /// An id for a world name: lowercase, runs of anything but letters and digits become one `-`.
    static func slug(_ name: String) -> String {
        var slug = ""
        for character in name.lowercased() {
            if character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.isEmpty, slug.last != "-" {
                slug.append("-")
            }
        }
        while slug.last == "-" { slug.removeLast() }
        return slug
    }

    func projectID(_ name: String) -> ProjectID { ProjectID(host: host, local: Self.slug(name)) }
    func sessionID(_ name: String) -> SessionID { SessionID(host: host, local: Self.slug(name)) }
    func agentID(_ name: String) -> AgentID { AgentID(host: host, local: Self.slug(name)) }
    func terminalID(_ name: String) -> TerminalID { TerminalID(host: host, local: Self.slug(name)) }

    // MARK: Providers

    /// The catalogs the world's providers offer (#1213): the status bar names the running model from them.
    func modelCatalogs() -> [ProviderID: [ModelInfo]] {
        var catalogs: [ProviderID: [ModelInfo]] = [:]
        for (id, provider) in [(ProviderID.claude, world.providers?.claude), (.codex, world.providers?.codex)] {
            guard let provider else { continue }
            catalogs[id] = provider.models.map {
                ModelInfo(value: $0.value, resolvedModel: $0.resolvedModel, displayName: $0.displayName, description: $0.description, effortLevels: $0.effortLevels)
            }
        }
        return catalogs
    }

    /// Each provider's usage under its System account (`default`, `default:codex`), as the daemon keys it: the windows
    /// reset the world's minutes after `now`.
    func usage() -> [AccountID: AccountUsage] {
        var usage: [AccountID: AccountUsage] = [:]
        for (id, provider) in [(ProviderID.claude, world.providers?.claude), (.codex, world.providers?.codex)] {
            guard let provider, let windows = provider.usage else { continue }
            func window(_ window: DemoWorld.Usage.Window, minutes: Int) -> UsageWindow {
                UsageWindow(utilization: window.utilization, resetsAt: now.addingTimeInterval(Double(window.resetsInMinutes) * 60), durationMinutes: minutes)
            }
            usage[Account.systemID(for: id)] = AccountUsage(
                fiveHour: window(windows.fiveHour, minutes: 300), sevenDay: window(windows.sevenDay, minutes: 10_080), updatedAt: now, plan: provider.plan)
        }
        return usage
    }

    /// The model every demo agent runs (Claude's), nil when the world names none.
    var runningModel: String? { world.providers?.claude?.model }

    static let cannedReply = "This is a demo with a made-up host, so nothing runs. Pair a host to chat with a real agent."

    /// What typed input gets back: the demo has no shell.
    static let echoLine = "\r\n\u{1B}[33mThis is a demo: no shell runs here. Pair a host to use a real terminal.\u{1B}[0m\r\n$ "

    // MARK: Projects

    private static func rootPath(_ project: DemoWorld.Project) -> String { "/Users/demo/\(project.name)" }

    private func path(of session: DemoWorld.Session, in project: DemoWorld.Project) -> String {
        switch session.workspace {
        case .root: Self.rootPath(project)
        case .worktree: "/Users/demo/.percolator/worktrees/\(Self.slug(project.name))/\(Self.slug(session.name))"
        }
    }

    func projects() -> [Project] {
        world.projects.map { project in
            Project(
                id: projectID(project.name), name: project.name, path: Self.rootPath(project), isGitRepository: true,
                settings: ProjectSettings(entries: [.tint: ProjectSettingEntry(user: .string(project.tint))], sharedAvailable: true)
            )
        }
    }

    /// The world's groups, in its order; each project's sessions in its order.
    func sidebar() -> SidebarLayout {
        var order: [ProjectID: [SessionID]] = [:]
        for project in world.projects { order[projectID(project.name)] = project.sessions.map { sessionID($0.name) } }
        let groups = world.groups.map { group in
            SidebarEntry.group(SidebarGroup(
                id: GroupID(host: host, local: "group-\(Self.slug(group.name))"), name: group.name,
                projectIDs: group.projects.map { projectID($0.name) }
            ))
        }
        let main = SidebarSpace(id: SpaceID(host: host, local: "main"), name: SidebarSpace.defaultName, color: .blue)
        return SidebarLayout(entries: groups, sessionOrder: order, spaces: [main])
    }

    // MARK: Sessions

    func sessions() -> [Session] {
        var sessions: [Session] = []
        for project in world.projects {
            for session in project.sessions { sessions.append(self.session(session, in: project, index: sessions.count)) }
        }
        return sessions
    }

    private func session(_ session: DemoWorld.Session, in project: DemoWorld.Project, index: Int) -> Session {
        let status: SessionStatus
        let turn: AgentTurnState?
        let lastActivity: TimeInterval
        switch session.turn {
        case let turn? where turn.approval != nil || turn.question != nil: (status, lastActivity) = (.waiting, -90)
        case let turn? where turn.steps != nil: (status, lastActivity) = (.running, -20)
        case .some: (status, lastActivity) = (.idle, -600)
        case nil: (status, lastActivity) = (.idle, -86_400)
        }
        switch status {
        case .running: turn = .running
        case .waiting: turn = .waiting
        default: turn = nil
        }
        let agent = Agent(
            id: agentID(session.name), conversationID: "conversation-\(Self.slug(session.name))", previousConversationIDs: [],
            turn: turn, effective: AgentSettings(model: runningModel), provider: .claude,
            turnStartedAt: turn == nil ? nil : now.addingTimeInterval(-40), pendingRequest: pendingSummary(session),
            unread: session.turn != nil && status == .idle && session.unread == true
        )
        let terminals = world.terminal.session == session.name ? [terminal(session, in: project)] : []
        return Session(
            id: sessionID(session.name), projectID: projectID(project.name), name: session.name,
            workspace: session.workspace == .root
                ? Workspace.root
                : Workspace.worktree(path: path(of: session, in: project), branch: Self.slug(session.name), baseRef: "main", owned: true),
            status: status, agents: [agent], terminals: terminals,
            createdAt: now.addingTimeInterval(-7200 - Double(index) * 600), lastActivityAt: now.addingTimeInterval(lastActivity),
            parentID: session.parent.map(sessionID)
        )
    }

    // MARK: Waiting requests

    func requestID(_ session: String) -> String { "request-\(Self.slug(session))" }
    private func toolUseID(_ session: String, _ index: Int) -> String { "tool-\(Self.slug(session))-\(index)" }

    /// The daemon's rule (`PendingRequestSummary.make`): the request's description, else its question, else its command.
    private func pendingSummary(_ session: DemoWorld.Session) -> PendingRequestSummary? {
        guard let request = request(forSession: session.name) else { return nil }
        let detail = request.description ?? request.questions?.first?.question ?? request.input.objectValue?["command"]?.stringValue
        return PendingRequestSummary(
            requestID: request.id, kind: request.questions == nil ? .approval : .question, tool: request.toolName, detail: detail
        )
    }

    /// The approval or question `session`'s agent waits on.
    func request(forSession name: String) -> PermissionRequest? {
        guard let session = world.projects.lazy.flatMap(\.sessions).first(where: { $0.name == name }), let turn = session.turn else { return nil }
        if let approval = turn.approval {
            return PermissionRequest(
                id: requestID(name), toolName: "Bash", toolUseID: toolUseID(name, 0),
                input: .object(["command": .string(approval.command), "description": .string(approval.description)]),
                description: approval.description, questions: nil
            )
        }
        if let question = turn.question {
            let asked = UserQuestion(
                question: question.question, header: question.header,
                options: question.options.map { QuestionOption(label: $0.label, description: $0.description) }, multiSelect: false
            )
            return PermissionRequest(
                id: requestID(name), toolName: "AskUserQuestion", toolUseID: toolUseID(name, 0), input: Self.input(asking: question),
                description: nil, questions: [asked]
            )
        }
        return nil
    }

    private static func input(asking question: DemoWorld.Question) -> JSONValue {
        .object(["questions": .array([.object([
            "question": .string(question.question), "header": .string(question.header), "multiSelect": .bool(false),
            "options": .array(question.options.map { .object(["label": .string($0.label), "description": .string($0.description)]) }),
        ])])])
    }

    /// What follows the person's answer to `request`: the tool's result (nil: the tool never ran) and the agent's last words.
    static func aftermath(of request: PermissionRequest, _ decision: PermissionDecision) -> (result: String?, reply: String) {
        let command = request.input.objectValue?["command"]?.stringValue ?? request.toolName
        switch decision {
        case .allow:
            return ("Done.", "Done: `\(command)` went through.")
        case .answers(let answers):
            let answer = answers.first { $0.answer != QuestionDraft.skipMessage }?.answer ?? ""
            return ("Answered: \(answer)", "Going with \u{201C}\(answer)\u{201D}. That's in place now.")
        case .deny:
            return request.questions == nil
                ? (nil, "Understood, I won't run `\(command)`. Everything else is in place.")
                : (nil, "Understood, I'll leave that open for now.")
        }
    }

    // MARK: Terminal

    private func terminal(_ session: DemoWorld.Session, in project: DemoWorld.Project) -> TerminalInfo {
        TerminalInfo(id: terminalID(session.name), name: "Terminal", command: nil, cwd: path(of: session, in: project), createdAt: now.addingTimeInterval(-900))
    }

    /// The terminal's tab, on the world's `terminal.session`.
    var terminalInfo: TerminalInfo? { sessions().lazy.flatMap(\.terminals).first }

    /// What the demo terminal shows when it opens: the world's lines, `$ ` lines with a coloured prompt, then a prompt.
    var scrollback: [String] {
        let prompt = "\u{1B}[1;32mdemo\u{1B}[0m \u{1B}[1;34m~/\(world.terminal.session)\u{1B}[0m $ "
        let lines = world.terminal.lines.map { line in
            (line.hasPrefix("$ ") ? prompt + line.dropFirst(2) : line) + "\r\n"
        }
        return lines + [prompt]
    }

    // MARK: Conversations

    func conversation(for agent: AgentID) -> Conversation {
        guard let project = world.projects.first(where: { $0.sessions.contains { Self.slug($0.name) == agent.local } }),
              let session = project.sessions.first(where: { Self.slug($0.name) == agent.local }) else { return Conversation() }
        var conversation = Conversation(info: AgentSessionInfo(
            conversationID: "conversation-\(agent.local)", model: runningModel, cwd: path(of: session, in: project),
            permissionMode: "default", slashCommands: [], agentVersion: "demo"
        ))
        guard let turn = session.turn else { return conversation }
        conversation.apply(.userMessage(UserMessage(id: "m1", text: turn.prompt, parentToolUseID: nil, sentAt: now.addingTimeInterval(-3000))))
        if let steps = turn.steps {
            // Mid-turn: the last Bash run (else the last step) is still running; nothing after it has happened yet.
            let running = Self.runningStep(steps)
            for (index, step) in steps.enumerated().prefix(running + 1) {
                let id = toolUseID(session.name, index)
                blocks(&conversation, "a\(index)", [.toolUse(ToolUse(id: id, name: step.tool, input: step.input))])
                guard index < running else { break }
                conversation.apply(.toolResult(ToolResult(toolUseID: id, content: step.result, isError: false, truncated: false)))
            }
        } else if let request = request(forSession: session.name) {
            blocks(&conversation, "a0", [.toolUse(ToolUse(id: toolUseID(session.name, 0), name: request.toolName, input: request.input))])
            conversation.apply(.permissionRequested(request))
        } else if let reply = turn.reply {
            blocks(&conversation, "a0", [.text(reply)])
            conversation.apply(.turnCompleted(TurnResult(
                isError: false, subtype: "success", text: nil, durationMs: 21_000, costUSD: 0.04, endedAt: now.addingTimeInterval(-600)
            )))
        }
        return conversation
    }

    /// The step a mid-turn session is on: its last `Bash` run, else its last step.
    private static func runningStep(_ steps: [DemoWorld.Step]) -> Int { steps.lastIndex { $0.tool == "Bash" } ?? steps.count - 1 }

    /// The mid-turn step still running in `session` (its tool use id and the world's result for it), nil when none is.
    func openStep(forSession name: String) -> (toolUseID: String, result: String)? {
        guard let steps = world.projects.lazy.flatMap(\.sessions).first(where: { $0.name == name })?.turn?.steps, !steps.isEmpty else { return nil }
        let running = Self.runningStep(steps)
        return (toolUseID(name, running), steps[running].result)
    }

    private func blocks(_ conversation: inout Conversation, _ id: String, _ blocks: [ContentBlock]) {
        conversation.apply(.assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: blocks, sentAt: now.addingTimeInterval(-2900))))
    }
}
