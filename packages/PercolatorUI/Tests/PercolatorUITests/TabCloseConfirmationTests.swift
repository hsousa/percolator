import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TabCloseConfirmationTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let shell = TerminalID(host: host, local: "shell")

    static func session(status: SessionStatus = .idle) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n",
            workspace: .root, status: status,
            agents: [Agent(id: agent, conversationID: "c", previousConversationIDs: [])],
            terminals: [
                TerminalInfo(id: shell, name: "zsh", command: nil, cwd: "/", createdAt: created),
            ],
            createdAt: created, lastActivityAt: created
        )
    }

    @Test func anAgentTabAlwaysAsksAndSaysWhenTheAgentIsWorking() {
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session())?.kind == .agent)
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(status: .running))?.kind == .workingAgent)
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(status: .waiting))?.kind == .workingAgent)
    }

    @Test func shellTerminalsDiffsAndUnknownSurfacesCloseAtOnce() {
        let session = Self.session(status: .running)
        #expect(TabCloseConfirmation(closing: .terminal(Self.shell), in: session) == nil)
        #expect(TabCloseConfirmation(closing: .diff, in: session) == nil)
        #expect(TabCloseConfirmation(closing: .settings, in: session) == nil)
        #expect(TabCloseConfirmation(closing: .tasks(Self.agent), in: session) == nil)
        #expect(TabCloseConfirmation(closing: .unknown(kind: "x", id: nil), in: session) == nil)
        #expect(TabCloseConfirmation(closing: .agent(AgentID(host: Self.host, local: "gone")), in: session) == nil)
    }

    @Test func eachKindHasItsOwnWording() {
        let kinds = [
            TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session()),
            TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(status: .running)),
        ].compactMap { $0 }
        #expect(Set(kinds.map(\.message)).count == 2)
        #expect(kinds.allSatisfy { !$0.title.isEmpty && !$0.confirmLabel.isEmpty })
    }

    /// #1535: where ⇧⌘T brings the tab back, only a working agent's asks, and says so.
    @Test func aTabThatCanReopenAsksOnlyWhileItsAgentWorks() throws {
        #expect(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(), canReopen: true) == nil)
        for status in [SessionStatus.running, .waiting] {
            let asked = try #require(TabCloseConfirmation(closing: .agent(Self.agent), in: Self.session(status: status), canReopen: true))
            #expect(asked.kind == .workingAgent)
            #expect(asked.message.contains("keeps working") && asked.message.contains("Reopen Closed Tab"))
            #expect(!asked.message.contains("can't"))
        }
    }
}
