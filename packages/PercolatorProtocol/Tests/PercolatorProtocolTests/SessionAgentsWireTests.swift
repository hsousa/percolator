import Foundation
import Testing
@testable import PercolatorProtocol

/// Adding, closing, reopening and naming a session's agents (225, #1454, ADR 0056).
@Suite(.timeLimit(.minutes(1))) struct SessionAgentsWireTests {
    private static let host = HostID(rawValue: "h")
    private static let first = AgentID(host: host, local: "a1")
    private static let second = AgentID(host: host, local: "a2")
    private static let sessionID = SessionID(host: host, local: "s")

    private func agent(_ id: AgentID, name: String? = nil, title: String? = nil) -> Agent {
        Agent(id: id, conversationID: nil, previousConversationIDs: [], name: name, title: title)
    }

    private func made(_ agents: [Agent], closed: [Agent]? = nil) -> Session {
        let date = Date(timeIntervalSince1970: 0)
        return Session(
            id: Self.sessionID, projectID: ProjectID(host: Self.host, local: "p"), name: "n", workspace: .root, status: .idle, agents: agents,
            createdAt: date, lastActivityAt: date, closedAgents: closed)
    }

    @Test(arguments: [
        (Request.agentCreate(AgentCreateParams(sessionID: sessionID, prompt: "fix it")),
         #"{"id":1,"method":"agent.create","params":{"prompt":"fix it","sessionID":"h:s"},"type":"req"}"#),
        (.agentCreate(AgentCreateParams(
            sessionID: sessionID, agentID: second, prompt: "", attachments: [], provider: .codex, accountID: "work", settings: AgentSettings(model: "m"))),
         #"{"id":1,"method":"agent.create","params":{"accountID":"work","agentID":"h:a2","attachments":[],"prompt":"","provider":"codex","sessionID":"h:s","settings":{"model":"m"}},"type":"req"}"#),
        (.agentClose(AgentCloseParams(agentID: first)), #"{"id":1,"method":"agent.close","params":{"agentID":"h:a1"},"type":"req"}"#),
        (.agentClose(AgentCloseParams(agentID: first, force: true)),
         #"{"id":1,"method":"agent.close","params":{"agentID":"h:a1","force":true},"type":"req"}"#),
        (.agentReopen(AgentTarget(agentID: first)), #"{"id":1,"method":"agent.reopen","params":{"agentID":"h:a1"},"type":"req"}"#),
        (.agentRename(AgentRenameParams(agentID: first, name: "Reviewer")),
         #"{"id":1,"method":"agent.rename","params":{"agentID":"h:a1","name":"Reviewer"},"type":"req"}"#),
        (.agentRename(AgentRenameParams(agentID: first, name: nil)), #"{"id":1,"method":"agent.rename","params":{"agentID":"h:a1"},"type":"req"}"#),
    ])
    func requestGoldens(_ request: Request, json: String) throws {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Envelope.request(id: 1, request))
        #expect(String(decoding: data, as: UTF8.self) == json)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
    }

    /// A close that can't be read must never stop work, nor a create land on another account.
    @Test(arguments: [
        #"{"id":1,"method":"agent.close","params":{"agentID":"h:a1","force":"no"},"type":"req"}"#,
        #"{"id":1,"method":"agent.create","params":{"accountID":3,"prompt":"p","sessionID":"h:s"},"type":"req"}"#,
        #"{"id":1,"method":"agent.create","params":{"sessionID":"h:s"},"type":"req"}"#,
    ])
    func malformedParamsAreRefused(_ json: String) {
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
    }

    @Test(arguments: ["agent.create", "agent.close", "agent.reopen", "agent.rename"])
    func anOlderDaemonIsNeverSentThem(_ method: String) {
        #expect(!ProtocolFeature.isSupported(method: method, byPeer: 223))
        #expect(ProtocolFeature.isSupported(method: method, byPeer: 225))
    }

    @Test func closedAgentsTravelApartFromTheLiveOnes() throws {
        let shown = made([agent(Self.first)], closed: [agent(Self.second, name: "Reviewer", title: "Review it")])
        let read = try PercolatorJSON.decoder().decode(Session.self, from: PercolatorJSON.encoder().encode(shown))
        #expect(read == shown)
        #expect(read.agents.map(\.id) == [Self.first])
        #expect(read.ownedAgents.map(\.id) == [Self.first, Self.second])
        #expect(read.effectiveLayout.main == [.agent(Self.first)], "a closed agent has no tab")
        var unread = shown
        unread.closedAgents?[0].unread = true
        #expect(!unread.unread, "nor a say in the session's state")
    }

    @Test func malformedClosedAgentsReadAsNone() throws {
        var object = try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(made([agent(Self.first)]))) as? [String: Any])
        #expect(object["closedAgents"] == nil, "nothing is written without any")
        object["closedAgents"] = [["id": 3]]
        let read = try PercolatorJSON.decoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(read == made([agent(Self.first)]))
    }

    @Test func anAgentAloneShowsItsProvidersNameUnlessThePersonNamedIt() {
        #expect(made([agent(Self.first, title: "Fix it")]).name(of: Self.first) == nil)
        #expect(made([agent(Self.first, name: "Mine", title: "Fix it")]).name(of: Self.first) == "Mine")
        let two = made([agent(Self.first, title: "Fix it"), agent(Self.second)])
        #expect(two.name(of: Self.first) == "Fix it")
        #expect(two.name(of: Self.second) == nil, "no prompt yet: the provider's")
        #expect(two.name(of: AgentID(host: Self.host, local: "ghost")) == nil)
    }

    // MARK: Who takes what names no agent

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test func theDefaultAgentIsTheOneThePersonLastPromptedElseTheLastActive() {
        var session = made([agent(Self.first), agent(Self.second)])
        #expect(session.defaultAgent?.id == Self.first, "nothing ran yet")
        session.agents[1].activeAt = at(5)
        #expect(session.defaultAgent?.id == Self.second)
        session.agents[0].activeAt = at(5)
        #expect(session.defaultAgent?.id == Self.first, "a tie is the earlier agent's")
        session.agents[0].promptedAt = at(1)
        session.agents[1].activeAt = at(9)
        #expect(session.defaultAgent?.id == Self.first, "activity never beats the person's prompt")
        session.agents[1].promptedAt = at(2)
        #expect(session.defaultAgent?.id == Self.second)
        #expect(made([]).defaultAgent == nil)
    }

    /// An added agent's own turns never make it the one that takes what names nobody, unless the person prompts it or it is alone.
    @Test func anAddedAgentIsTheDefaultOneOnlyOnceThePersonPromptsItOrItIsAlone() {
        var session = made([agent(Self.first), agent(Self.second)])
        session.agents[1].addedBy = Self.first
        session.agents[1].activeAt = at(9)
        #expect(session.defaultAgent?.id == Self.first)
        session.agents[1].promptedAt = at(10)
        #expect(session.defaultAgent?.id == Self.second)
        session.agents[1].promptedAt = nil
        session.agents.removeFirst()
        #expect(session.defaultAgent?.id == Self.second)
    }

    @Test func anAgentThatClosedLeavesItsPlaceToTheDefaultOne() {
        var session = made([agent(Self.first), agent(Self.second)])
        session.agents[1].promptedAt = at(2)
        #expect(session.recipient(for: Self.first) == Self.first)
        #expect(session.recipient(for: nil) == Self.second)
        #expect(session.recipient(for: AgentID(host: Self.host, local: "closed")) == Self.second)
        #expect(made([]).recipient(for: Self.first) == nil)
    }

    @Test func theNewIdsAreOptionalAndTolerant() throws {
        func read<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try PercolatorJSON.decoder().decode(type, from: Data(json.utf8)) }
        #expect(try read(SessionSendParams.self, #"{"sessionID":"h:s","to":"h:t","text":"x"}"#).toAgent == nil)
        #expect(throws: (any Error).self) { try read(SessionSendParams.self, #"{"sessionID":"h:s","to":"h:t","text":"x","toAgent":4}"#) }
        #expect(try read(HostNotification.self, #"{"id":"n","kind":"finished","sessionID":"h:s"}"#).agentID == nil)
        var object = try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(made([agent(Self.first)]))) as? [String: Any])
        object["parentAgentID"] = 7
        object["agents"] = [["id": "h:a1", "previousConversationIDs": [], "unread": false, "promptedAt": "soon", "activeAt": 3]]
        let session = try PercolatorJSON.decoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(session.parentAgentID == nil && session.agents[0].promptedAt == nil && session.agents[0].activeAt == nil)
    }
}
