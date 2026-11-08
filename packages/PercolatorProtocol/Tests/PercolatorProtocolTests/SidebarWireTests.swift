import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SidebarWireTests {
    private static let host = HostID(rawValue: "h")
    private static let agentID = AgentID(host: host, local: "a")
    private static let date = Date(timeIntervalSince1970: 0)

    private func makeAgent() -> Agent {
        Agent(id: Self.agentID, conversationID: "c", previousConversationIDs: [])
    }

    private func makeSession() -> Session {
        Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "n", workspace: .root,
            status: .idle, agents: [], createdAt: Self.date, lastActivityAt: Self.date
        )
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])
    }

    private func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    @Test func agentWithoutNewFieldsDecodesAsNil() throws {
        var json = try object(makeAgent())
        json["turnStartedAt"] = nil
        json["pendingRequest"] = nil
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: data(json))
        #expect(agent.turnStartedAt == nil)
        #expect(agent.pendingRequest == nil)
    }

    @Test func newFieldsRoundTrip() throws {
        var agent = makeAgent()
        agent.turnStartedAt = Date(timeIntervalSince1970: 1_000)
        agent.pendingRequest = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "swift test", count: 2)
        let back = try PercolatorJSON.decoder().decode(Agent.self, from: PercolatorJSON.encoder().encode(agent))
        #expect(back == agent)
        #expect(back.pendingRequest?.count == 2)
    }

    @Test func malformedNewFieldsReadAsUnsetNotAFailedSnapshot() throws {
        var json = try object(makeAgent())
        json["pendingRequest"] = "oops"
        json["turnStartedAt"] = ["not": "a date"]
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: data(json))
        #expect(agent.pendingRequest == nil)
        #expect(agent.turnStartedAt == nil)
        #expect(agent.id == Self.agentID)
    }

    @Test func unknownPendingKindDecodesAsQuestion() throws {
        let json = #"{"requestID":"r","kind":"banana","tool":"X","count":1}"#
        let summary = try PercolatorJSON.decoder().decode(PendingRequestSummary.self, from: Data(json.utf8))
        #expect(summary.kind == .question)
        #expect(summary.detail == nil)
    }

    @Test func aPartlyValidPendingRequestReadsAsNone() throws {
        var json = try object(makeAgent())
        json["pendingRequest"] = ["requestID": "r", "kind": "approval", "count": 1] // no `tool`
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: data(json))
        #expect(agent.pendingRequest == nil)
        #expect(agent.id == Self.agentID)
    }

    @Test func sessionGitRoundTripsAndOldSessionHasNone() throws {
        var session = makeSession()
        #expect(session.git == nil)
        session.git = GitSummary(branch: "main", detached: false, additions: 3, deletions: 1, ahead: 2, behind: 4, dirtyFiles: 5)
        let back = try PercolatorJSON.decoder().decode(Session.self, from: PercolatorJSON.encoder().encode(session))
        #expect(back == session)
        #expect(back.git?.dirtyFiles == 5)

        var old = try object(session)
        old["git"] = nil
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: data(old)).git == nil)

        old["git"] = 7
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: data(old)).git == nil)
    }
}
