import Foundation
import Testing
@testable import PercolatorProtocol

/// #905: `agent.compact` queues a visible compaction turn behind the running one; the answer says whether one is queued
/// and what the context held.
@Suite(.timeLimit(.minutes(1))) struct AgentCompactWireTests {
    private let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func theRequestIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.request(id: 4, .agentCompact(AgentCompactParams(agentID: agent, focus: "the parser", minTokens: 50_000)))
        let text = try json(envelope)
        #expect(text == #"{"id":4,"method":"agent.compact","params":{"agentID":"h:a","focus":"the parser","minTokens":50000},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func theBareRequestOmitsTheOptionalFields() throws {
        let envelope = Envelope.request(id: 4, .agentCompact(AgentCompactParams(agentID: agent)))
        let text = try json(envelope)
        #expect(text == #"{"id":4,"method":"agent.compact","params":{"agentID":"h:a"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func theResponseIsPinnedByGoldenJSON() throws {
        let result = AgentCompactResult(queued: false, contextTokens: 1200, skipped: .small)
        let envelope = Envelope.response(id: 4, .agentCompact(result))
        let text = try json(envelope)
        #expect(text == #"{"id":4,"ok":true,"result":{"kind":"agentCompact","value":{"contextTokens":1200,"queued":false,"skipped":"small"}},"type":"res"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func malformedParamsOptionalsReadNil() throws {
        let params = try decode(AgentCompactParams.self, #"{"agentID":"h:a","focus":7,"minTokens":"x"}"#)
        #expect(params == AgentCompactParams(agentID: agent))
    }

    @Test func paramsWithoutAnAgentFailToDecode() {
        #expect(throws: DecodingError.self) { try decode(AgentCompactParams.self, #"{"focus":"x"}"#) }
    }

    @Test func malformedResultOptionalsReadNil() throws {
        let negative = try decode(AgentCompactResult.self, #"{"queued":true,"contextTokens":-5}"#)
        #expect(negative == AgentCompactResult(queued: true))
        let malformed = try decode(AgentCompactResult.self, #"{"queued":true,"contextTokens":"x","skipped":3}"#)
        #expect(malformed == AgentCompactResult(queued: true))
        let unknown = try decode(AgentCompactResult.self, #"{"queued":false,"contextTokens":9,"skipped":"later"}"#)
        #expect(unknown == AgentCompactResult(queued: false, contextTokens: 9))
        let known = try decode(AgentCompactResult.self, #"{"queued":false,"skipped":"alreadyQueued"}"#)
        #expect(known.skipped == .alreadyQueued)
    }

    @Test func aResultWithoutQueuedFailsToDecode() {
        #expect(throws: DecodingError.self) { try decode(AgentCompactResult.self, #"{"contextTokens":3}"#) }
    }
}
