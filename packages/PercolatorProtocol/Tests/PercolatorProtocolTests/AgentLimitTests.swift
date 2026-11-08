import Foundation
import Testing

@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct AgentLimitTests {
    private let reset = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func limitReachedRoundTripsWithTypeName() throws {
        let limit = AgentLimit(kind: .weekly, resetsAt: reset, overageAvailable: true, accountID: "work")
        let event = AgentEvent.limitReached(limit)
        let data = try PercolatorJSON.encoder().encode(event)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "limitReached")
        #expect(try PercolatorJSON.decoder().decode(AgentEvent.self, from: data) == event)
    }

    @Test func minimalLimitRoundTrips() throws {
        let limit = AgentLimit(kind: .session)
        let data = try PercolatorJSON.encoder().encode(limit)
        #expect(try PercolatorJSON.decoder().decode(AgentLimit.self, from: data) == limit)
    }

    @Test func unknownKindDecodesAsOther() throws {
        let json = #"{"type":"limitReached","value":{"kind":"opus-monthly","overageAvailable":false}}"#
        let event = try PercolatorJSON.decoder().decode(AgentEvent.self, from: Data(json.utf8))
        #expect(event == .limitReached(AgentLimit(kind: .other, overageAvailable: false)))
    }

    @Test func malformedLimitPayloadIsUnrecognizedNotAFailure() throws {
        let json = #"{"type":"limitReached","value":{"kind":5}}"#
        let event = try PercolatorJSON.decoder().decode(AgentEvent.self, from: Data(json.utf8))
        guard case .unrecognized = event else {
            Issue.record("expected unrecognized, got \(event)")
            return
        }
    }

    @Test func agentWithoutLimitDecodes() throws {
        let json = #"{"id":"h:a","previousConversationIDs":[]}"#
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: Data(json.utf8))
        #expect(agent.limit == nil)
    }

    @Test func agentLimitRoundTripsAndBadLimitReadsAsNil() throws {
        let id = AgentID(host: HostID(rawValue: "h"), local: "a")
        let agent = Agent(id: id, conversationID: nil, previousConversationIDs: [], limit: AgentLimit(kind: .session, resetsAt: reset))
        let data = try PercolatorJSON.encoder().encode(agent)
        #expect(try PercolatorJSON.decoder().decode(Agent.self, from: data) == agent)
        let bad = #"{"id":"h:a","previousConversationIDs":[],"limit":"nonsense"}"#
        #expect(try PercolatorJSON.decoder().decode(Agent.self, from: Data(bad.utf8)).limit == nil)
    }

    @Test func isActiveBoundaries() {
        let limit = AgentLimit(kind: .session, resetsAt: reset)
        #expect(limit.isActive(at: reset.addingTimeInterval(-1)))
        #expect(!limit.isActive(at: reset))
        #expect(!limit.isActive(at: reset.addingTimeInterval(1)))
        #expect(AgentLimit(kind: .other).isActive(at: reset))
    }

    @Test func conversationIgnoresLimitReached() {
        var conversation = Conversation()
        conversation.apply(.limitReached(AgentLimit(kind: .session)))
        #expect(conversation.items.isEmpty)
    }
}
