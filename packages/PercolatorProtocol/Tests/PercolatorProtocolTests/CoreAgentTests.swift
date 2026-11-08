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

    @Test func theFirstAgentIsTheCoreAndItsTabCannotClose() {
        let session = Self.session(agents: [Self.core, Self.extra])
        #expect(session.coreAgentID == Self.core)
        #expect(!session.canClose(.agent(Self.core)))
        #expect(session.canClose(.agent(Self.extra)))
        #expect(session.canClose(.tasks(Self.core)))
        #expect(session.canClose(.diff))
    }

    @Test func theHomesHomeTabCannotCloseButAnotherSessionsCan() {
        let session = Self.session(agents: [Self.core])
        #expect(!session.canClose(.home, isHome: true))
        #expect(session.canClose(.home))
        #expect(session.canClose(.diff, isHome: true))
        #expect(!session.canClose(.agent(Self.core), isHome: true))
    }

    @Test func aSessionWithoutAgentsHasNoCore() {
        let session = Self.session(agents: [])
        #expect(session.coreAgentID == nil)
        #expect(session.canClose(.agent(Self.core)))
    }
}
