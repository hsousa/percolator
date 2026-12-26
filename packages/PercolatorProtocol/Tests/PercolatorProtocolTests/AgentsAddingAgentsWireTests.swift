import Foundation
import Testing
@testable import PercolatorProtocol

/// #1454 (ADR 0056): agents add, list and message agents of their own session (227).
@Suite(.timeLimit(.minutes(1))) struct AgentsAddingAgentsWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func json(_ value: some Encodable) throws -> String { String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self) }
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try PercolatorJSON.decoder().decode(type, from: Data(json.utf8)) }

    @Test func aSpawnSaysItWantsAnAgentAndNeverQuietlyASession() throws {
        let params = SessionSpawnParams(sessionID: Self.session, prompt: "x", asAgent: true)
        #expect(try json(params) == #"{"asAgent":true,"prompt":"x","sessionID":"h:s"}"#)
        #expect(try decode(SessionSpawnParams.self, try json(params)) == params)
        #expect(try decode(SessionSpawnParams.self, #"{"prompt":"x","sessionID":"h:s"}"#).asAgent == nil)
        #expect(throws: DecodingError.self) { try decode(SessionSpawnParams.self, #"{"asAgent":"yes","prompt":"x","sessionID":"h:s"}"#) }
    }

    /// #1621 (246).
    @Test func aSpawnNamesTheAgentItAdds() throws {
        let params = SessionSpawnParams(sessionID: Self.session, prompt: "x", asAgent: true, name: "Images")
        #expect(try json(params) == #"{"asAgent":true,"name":"Images","prompt":"x","sessionID":"h:s"}"#)
        #expect(try decode(SessionSpawnParams.self, try json(params)) == params)
        #expect(try decode(SessionSpawnParams.self, #"{"name":4,"prompt":"x","sessionID":"h:s"}"#).name == nil)
        #expect(try decode(SessionSpawnParams.self, #"{"name":"","prompt":"x","sessionID":"h:s"}"#).name == nil)
    }

    @Test func aPlansAgentItemSaysWhereItWorks() throws {
        let item = SpawnPlanItem(id: "i", title: "t", purpose: "p", workspace: .session)
        #expect(item.isAgent && !SpawnPlanItem(id: "i", title: "t", purpose: "p").isAgent)
        #expect(try json(item) == #"{"id":"i","purpose":"p","title":"t","workspace":"session"}"#)
        #expect(try decode(SpawnPlanItem.self, try json(item)) == item)
        let draft = SpawnPlanDraftItem(title: "t", purpose: "p", asAgent: true)
        #expect(try json(draft) == #"{"asAgent":true,"purpose":"p","title":"t"}"#)
    }

    @Test func aDigestListsItsAgentsAndDropsAnUnreadableOneAlone() throws {
        let text = #"""
        {"agents":[{"id":"h:a","isCaller":true,"provider":"claude"},{"id":4},{"id":"h:b","isAddedByCaller":true,"name":"review","provider":"codex","turn":"running"}],
         "id":"h:s","name":"n","projectID":"h:p","projectName":"P","status":"idle"}
        """#
        let agents = try #require(try decode(SessionDigest.self, text).agents)
        #expect(agents.map(\.id.local) == ["a", "b"] && agents[0].isCaller == true && agents[1].isAddedByCaller == true)
        #expect(agents[1].name == "review" && agents[1].provider == .codex && agents[1].turn == .running)
        #expect(try decode(SessionDigest.self, #"{"id":"h:s","name":"n","projectID":"h:p","projectName":"P","status":"idle"}"#).agents == nil)
    }

    @Test func anAgentKeepsWhoAddedIt() throws {
        let (id, adder) = (AgentID(host: Self.session.host, local: "a"), AgentID(host: Self.session.host, local: "b"))
        let agent = Agent(id: id, conversationID: nil, previousConversationIDs: [], addedBy: adder)
        #expect(try decode(Agent.self, try json(agent)).addedBy == adder)
        #expect(try decode(Agent.self, #"{"addedBy":7,"id":"h:a"}"#).addedBy == nil)
    }
}
