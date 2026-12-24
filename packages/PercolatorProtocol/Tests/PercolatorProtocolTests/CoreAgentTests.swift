import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct CoreAgentTests {
    static let host = HostID(rawValue: "h")
    static let core = AgentID(host: host, local: "core")
    static let extra = AgentID(host: host, local: "extra")

    static func session(agents: [AgentID]) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root, status: .idle,
            agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
            terminals: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    /// ADR 0056: no agent is special, and an agent's tab closes with its agent (`agent.close`), never as a layout change.
    @Test func noAgentsTabClosesAsALayoutChange() {
        let session = Self.session(agents: [Self.core, Self.extra])
        #expect(!session.canClose(.agent(Self.core)))
        #expect(!session.canClose(.agent(Self.extra)))
        #expect(session.canClose(.tasks(Self.core)))
        #expect(session.canClose(.diff))
    }

    /// #893: a retired Home tab from an older layout closes like any other tab.
    @Test func aRetiredHomeTabCanClose() {
        let session = Self.session(agents: [Self.core])
        #expect(session.canClose(.unknown(kind: "home", id: nil)))
    }

    @Test func aSessionWithoutAgentsHasNothingToShowAndSurvivesTheWire() throws {
        let session = Self.session(agents: [])
        #expect(session.effectiveLayout.main.isEmpty)
        #expect(!session.unread && session.outcome == nil && session.soleAgent == nil)
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: PercolatorJSON.encoder().encode(session)) == session)
    }
}
