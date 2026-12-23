import Foundation
import Testing
@testable import PercolatorProtocol

/// An agent's own account, unread mark and outcome (225, #1454, ADR 0056), and the session-wide values they replaced.
@Suite(.timeLimit(.minutes(1))) struct AgentOwnStateWireTests {
    private static let host = HostID(rawValue: "h")
    private static let first = AgentID(host: host, local: "a1")
    private static let second = AgentID(host: host, local: "a2")

    private func outcome(_ state: SessionOutcomeState, at seconds: TimeInterval = 0) -> SessionOutcome {
        SessionOutcome(state: state, summary: state.rawValue, at: Date(timeIntervalSince1970: seconds))
    }

    private func agent(_ id: AgentID, account: AccountID? = nil, unread: Bool = false, outcome: SessionOutcome? = nil) -> Agent {
        Agent(id: id, conversationID: nil, previousConversationIDs: [], accountID: account, unread: unread, outcome: outcome)
    }

    private func session(_ agents: [Agent]) -> Session {
        let date = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "n", workspace: .root,
            status: .idle, agents: agents, createdAt: date, lastActivityAt: date)
    }

    private func json(_ value: some Encodable) throws -> String { String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self) }
    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    /// A session as a build before 225 wrote it: the three values on the session, none on its agents.
    private func older(_ sessionFields: String, agents: String = #"{"id":"h:a1","previousConversationIDs":[]}"#) -> String {
        #"{"agents":[\#(agents)],"createdAt":"1970-01-01T00:00:00Z","id":"h:s","lastActivityAt":"1970-01-01T00:00:00Z","name":"n","projectID":"h:p","status":"idle","terminals":[],"workspace":{"root":{}}\#(sessionFields)}"#
    }

    @Test func anAgentCarriesItsOwnState() throws {
        let own = agent(Self.first, account: "work", unread: true, outcome: outcome(.blocked))
        #expect(try json(own) == #"{"accountID":"work","id":"h:a1","outcome":{"at":"1970-01-01T00:00:00.000Z","state":"blocked","summary":"blocked"},"previousConversationIDs":[],"unread":true}"#)
        #expect(try decode(Agent.self, try json(own)) == own)
        #expect(try json(agent(Self.first)) == #"{"id":"h:a1","previousConversationIDs":[],"unread":false}"#, "unread is always written")
    }

    @Test func malformedStateReadsAsNoneButNeverAsAnotherLogin() throws {
        let read = try decode(Agent.self, #"{"id":"h:a1","previousConversationIDs":[],"unread":3,"outcome":{"state":"someday"}}"#)
        #expect(read == agent(Self.first))
        #expect(throws: DecodingError.self) { try decode(Agent.self, #"{"id":"h:a1","previousConversationIDs":[],"accountID":3}"#) }
    }

    @Test func anOlderSessionsStateMovesToItsAgents() throws {
        let fields = #","accountID":"work","unread":true,"outcome":{"at":"1970-01-01T00:00:05Z","state":"handoff","summary":"land it"}"#
        let two = #"{"id":"h:a1","previousConversationIDs":[]},{"id":"h:a2","previousConversationIDs":[]}"#
        let read = try decode(Session.self, older(fields, agents: two))
        #expect(read.agents.map(\.id) == [Self.first, Self.second])
        for agent in read.agents {
            #expect(agent.accountID == "work" && agent.unread)
            #expect(agent.outcome?.state == .handoff && agent.outcome?.summary == "land it")
        }
        #expect(try decode(Session.self, try json(read)) == read, "stored again, it reads the same")
        let plain = try decode(Session.self, older(""))
        #expect(plain.agents == [agent(Self.first)])
        #expect(try decode(Session.self, older(fields, agents: "")).agents.isEmpty)
    }

    @Test func agentsWithTheirOwnStateIgnoreTheSessionsValues() throws {
        let mixed = session([agent(Self.first, account: "work", unread: true, outcome: outcome(.done)), agent(Self.second)])
        let read = try decode(Session.self, try json(mixed))
        #expect(read == mixed)
        #expect(read.agents[1] == agent(Self.second), "nothing of the first agent's leaks to the second")
    }

    @Test func olderPeersStillGetTheSessionsValues() throws {
        let shown = session([agent(Self.first, account: "work", unread: false), agent(Self.second, unread: true, outcome: outcome(.failed))])
        let object = try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(shown)) as? [String: Any])
        #expect(object["unread"] as? Bool == true)
        #expect(object["accountID"] as? String == "work")
        #expect((object["outcome"] as? [String: Any])?["state"] as? String == "failed")
    }

    @Test(arguments: [
        ([SessionOutcomeState.done, .handoff], SessionOutcomeState.handoff), ([.handoff, .blocked], .blocked), ([.failed, .done], .failed),
        ([.done, .done], .done),
    ])
    func theMostUrgentReportSpeaksForTheSession(_ states: [SessionOutcomeState], expected: SessionOutcomeState) {
        let agents = zip([Self.first, Self.second], states).map { agent($0, outcome: outcome($1)) }
        #expect(session(agents).outcome?.state == expected)
        #expect(session(agents.reversed()).outcome?.state == expected)
        #expect(session([agent(Self.first)] + agents.suffix(1)).outcome == agents[1].outcome, "an agent without a report says nothing")
    }

    @Test func equallyUrgentReportsShowTheNewest() {
        let (old, new) = (outcome(.blocked, at: 1), outcome(.failed, at: 2))
        #expect(session([agent(Self.first, outcome: new), agent(Self.second, outcome: old)]).outcome == new)
        #expect(session([agent(Self.first, outcome: old), agent(Self.second, outcome: new)]).outcome == new)
        #expect(session([]).outcome == nil)
    }

    @Test func seeingOneAgentLeavesTheOthersUnread() {
        var shown = session([agent(Self.first, unread: true), agent(Self.second, unread: true)])
        shown.markSeen(Self.first)
        #expect(shown.agents.map(\.unread) == [false, true] && shown.unread)
        shown.markSeen()
        #expect(!shown.unread)
    }

    @Test func requestsNameTheAgentAndOlderOnesDoNot() throws {
        let id = SessionID(host: Self.host, local: "s")
        #expect(try json(SessionSeenParams(sessionID: id)) == #"{"sessionID":"h:s"}"#)
        #expect(try decode(SessionSeenParams.self, #"{"agentID":"h:a2","sessionID":"h:s"}"#) == SessionSeenParams(sessionID: id, agentID: Self.second))
        #expect(throws: DecodingError.self) { try decode(SessionSeenParams.self, #"{"agentID":3,"sessionID":"h:s"}"#) }
        #expect(try decode(SetAccountParams.self, #"{"sessionID":"h:s"}"#).agentID == nil)
        #expect(throws: DecodingError.self) { try decode(SetAccountParams.self, #"{"agentID":3,"sessionID":"h:s"}"#) }
    }
}
