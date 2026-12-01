import Foundation
import PercolatorProtocol

/// The demo host's made-up state: two projects, three sessions (one agent mid-turn with a terminal, one waiting on an
/// approval, one done and unread).
struct DemoFixtures {
    static let hostID = HostID(rawValue: "demo")

    let host: HostID
    let now: Date

    var orchard: Project { Project(id: ProjectID(host: host, local: "orchard"), name: "Orchard", path: "/Users/demo/Orchard", isGitRepository: true) }
    var notes: Project { Project(id: ProjectID(host: host, local: "notes"), name: "Notes", path: "/Users/demo/Notes", isGitRepository: true) }

    func sessionID(_ name: String) -> SessionID { SessionID(host: host, local: name) }
    func agentID(_ name: String) -> AgentID { AgentID(host: host, local: name) }
    func terminalID(_ name: String) -> TerminalID { TerminalID(host: host, local: name) }

    static let fixTitle = "Fix login redirect"
    static let themeTitle = "Add dark mode"
    static let readmeTitle = "Update the README"

    var fixTerminal: TerminalInfo {
        TerminalInfo(id: terminalID("fix-tests"), name: "Tests", command: nil, cwd: "/Users/demo/Orchard", createdAt: now.addingTimeInterval(-900))
    }

    /// What the demo terminal shows when it opens.
    static let scrollback: [String] = [
        "\u{1B}[1;32mdemo@orchard\u{1B}[0m \u{1B}[1;34m~/Orchard\u{1B}[0m $ swift test\r\n",
        "Building for debugging...\r\n",
        "[12/12] Compiling OrchardTests LoginTests.swift\r\n",
        "Test Suite 'All tests' started.\r\n",
        "\u{1B}[32m✔\u{1B}[0m Test redirectsToDashboard() passed after 0.012 seconds.\r\n",
        "\u{1B}[32m✔\u{1B}[0m Test keepsReturnURL() passed after 0.008 seconds.\r\n",
        "\u{1B}[32m✔\u{1B}[0m Test rejectsExternalHosts() passed after 0.004 seconds.\r\n",
        "\u{1B}[1mExecuted 3 tests, with 0 failures\u{1B}[0m\r\n",
        "\u{1B}[1;32mdemo@orchard\u{1B}[0m \u{1B}[1;34m~/Orchard\u{1B}[0m $ ",
    ]

    /// What typed input gets back: the demo has no shell.
    static let echoLine = "\r\n\u{1B}[33mThis is a demo: no shell runs here. Pair a host to use a real terminal.\u{1B}[0m\r\n$ "

    static let cannedReply = "This is a demo with a made-up host, so nothing runs. Pair a host to chat with a real agent."

    func projects() -> [Project] { [orchard, notes] }

    func sessions() -> [Session] {
        [fixSession(), themeSession(), readmeSession()]
    }

    private func agent(_ name: String, turn: AgentTurnState? = nil, pending: PendingRequestSummary? = nil) -> Agent {
        Agent(
            id: agentID(name), conversationID: "conversation-\(name)", previousConversationIDs: [], turn: turn,
            provider: .claude, turnStartedAt: turn == nil ? nil : now.addingTimeInterval(-40), pendingRequest: pending
        )
    }

    private func fixSession() -> Session {
        Session(
            id: sessionID("fix"), projectID: orchard.id, name: Self.fixTitle, workspace: .root, status: .running,
            agents: [agent("fix", turn: .running)], terminals: [fixTerminal],
            createdAt: now.addingTimeInterval(-3600), lastActivityAt: now.addingTimeInterval(-20)
        )
    }

    static let approvalRequestID = "demo-approval"

    func approvalRequest() -> PermissionRequest {
        PermissionRequest(
            id: Self.approvalRequestID, toolName: "Bash", toolUseID: "tool-theme",
            input: .object(["command": .string("swift build")]), description: "Build the app with the new theme", questions: nil
        )
    }

    private func themeSession() -> Session {
        let pending = PendingRequestSummary(requestID: Self.approvalRequestID, kind: .approval, tool: "Bash", detail: "swift build")
        return Session(
            id: sessionID("theme"), projectID: orchard.id, name: Self.themeTitle, workspace: .root, status: .waiting,
            agents: [agent("theme", turn: .waiting, pending: pending)],
            createdAt: now.addingTimeInterval(-7200), lastActivityAt: now.addingTimeInterval(-90)
        )
    }

    private func readmeSession() -> Session {
        Session(
            id: sessionID("readme"), projectID: notes.id, name: Self.readmeTitle, workspace: .root, status: .idle,
            agents: [agent("readme")], createdAt: now.addingTimeInterval(-86_400), lastActivityAt: now.addingTimeInterval(-600),
            unread: true
        )
    }

    // MARK: Conversations

    func conversation(for agent: AgentID) -> Conversation {
        var conversation = Conversation(info: AgentSessionInfo(
            conversationID: "conversation-\(agent.local)", model: "claude-sonnet-5-5", cwd: orchard.path, permissionMode: "default",
            slashCommands: [], agentVersion: "demo"
        ))
        switch agent.local {
        case "fix":
            say(&conversation, "m1", user: "The login redirect drops the return URL. Can you fix it and run the tests?")
            say(&conversation, "a1", assistant: "I'll look at how the redirect is built and keep the return URL.")
            conversation.apply(.messageStarted(MessageStart(messageID: "a2", parentToolUseID: nil)))
            conversation.apply(.blockStarted(BlockStart(messageID: "a2", index: 0, block: .text("Updated the redirect to carry the return URL. Running the tests now"))))
        case "theme":
            say(&conversation, "m1", user: "Add a dark mode that follows the system setting.")
            say(&conversation, "a1", assistant: "I added a theme type and wired it to the system appearance. I need to build to check it compiles.")
            conversation.apply(.permissionRequested(approvalRequest()))
        default:
            say(&conversation, "m1", user: "Update the README with the new install steps.")
            say(&conversation, "a1", assistant: "Done: the README now lists the install steps and the supported platforms.")
            conversation.apply(.turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 21_000, costUSD: 0.04, endedAt: now.addingTimeInterval(-600))))
        }
        return conversation
    }

    private func say(_ conversation: inout Conversation, _ id: String, user: String) {
        conversation.apply(.userMessage(UserMessage(id: id, text: user, parentToolUseID: nil, sentAt: now.addingTimeInterval(-3000))))
    }

    private func say(_ conversation: inout Conversation, _ id: String, assistant text: String) {
        conversation.apply(.assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [.text(text)], sentAt: now.addingTimeInterval(-2900))))
    }
}
