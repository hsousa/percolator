import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TabCloseConfirmationTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let shell = TerminalID(host: host, local: "shell")
    static let handoff = TerminalID(host: host, local: "handoff")

    static func session(status: SessionStatus = .idle, mode: AgentMode = .rendered) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n",
            workspace: .root, status: status,
            agents: [Agent(id: agent, conversationID: "c", previousConversationIDs: [], mode: mode)],
            terminals: [
                TerminalInfo(id: shell, name: "zsh", command: nil, cwd: "/", createdAt: created),
                TerminalInfo(id: handoff, name: "claude", command: "claude --resume c", cwd: "/", createdAt: created, agentID: agent),
            ],
            createdAt: created, lastActivityAt: created
        )
    }

    @Test func anAgentTabAlwaysAsksAndSaysWhenTheAgentIsWorking() {
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session())?.kind == .agent)
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(status: .running))?.kind == .workingAgent)
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(status: .waiting))?.kind == .workingAgent)
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(mode: .terminal))?.kind == .agent)
    }

    @Test func theHandOffTerminalAsksOnlyWhileTheHandOffRuns() {
        let running = TabCloseConfirmation(closing: .terminal(Self.handoff), in: Self.session(mode: .terminal))
        #expect(running?.kind == .handoffTerminal)
        #expect(running?.sessionID == Self.session().id)
        // A leftover agent terminal (the hand-off is over) closes like any other.
        #expect(TabCloseConfirmation(closing: .terminal(Self.handoff), in: Self.session()) == nil)
    }

    @Test func shellTerminalsDiffsAndUnknownSurfacesCloseAtOnce() {
        let session = Self.session(status: .running, mode: .terminal)
        #expect(TabCloseConfirmation(closing: .terminal(Self.shell), in: session) == nil)
        #expect(TabCloseConfirmation(closing: .diff, in: session) == nil)
        #expect(TabCloseConfirmation(closing: .settings, in: session) == nil)
        #expect(TabCloseConfirmation(closing: .tasks(Self.agent), in: session) == nil)
        #expect(TabCloseConfirmation(closing: .unknown(kind: "x", id: nil), in: session) == nil)
        #expect(TabCloseConfirmation(closing: .agent(AgentID(host: Self.host, local: "gone")), in: session) == nil)
    }

    @Test func theHandOffMessageNamesTheProvider() {
        let session = Self.session(mode: .terminal)
        let claude = TabCloseConfirmation(closing: .terminal(Self.handoff), in: session)
        #expect(claude?.message == "This ends the Claude session running in the terminal. The conversation goes back to the agent's tab.")
        #expect(claude?.providerName == "Claude")
        var codexSession = session
        codexSession.agents[0].provider = "codex"
        let codex = TabCloseConfirmation(
            closing: .terminal(Self.handoff), in: codexSession, providerName: { $0 == "codex" ? "Codex" : "Claude" })
        #expect(codex?.message == "This ends the Codex session running in the terminal. The conversation goes back to the agent's tab.")
        // The agent's own tab does not name a provider in its text.
        let tab = TabCloseConfirmation(closing: .agent(Self.agent), in: codexSession, providerName: { _ in "Codex" })
        #expect(tab?.message == "The agent keeps its conversation, but its tab can't be opened again yet.")
    }

    @Test func eachKindHasItsOwnWording() {
        let kinds = [
            TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session()),
            TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(status: .running)),
            TabCloseConfirmation(closing: .terminal(Self.handoff), in: Self.session(mode: .terminal)),
        ].compactMap { $0 }
        #expect(Set(kinds.map(\.message)).count == 3)
        #expect(kinds.allSatisfy { !$0.title.isEmpty && !$0.confirmLabel.isEmpty })
    }
}
