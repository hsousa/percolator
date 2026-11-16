import Foundation
import Testing
@testable import PercolatorProtocol

/// #630: `agent.context` carries an agent's context usage off `session.upserted`.
@Suite(.timeLimit(.minutes(1))) struct AgentContextWireTests {
    static let host = HostID(rawValue: "h")
    static let context = AgentContext(
        sessionID: SessionID(host: host, local: "s"), agentID: AgentID(host: host, local: "a"),
        context: ContextUsage(usedTokens: 1200, windowTokens: 200_000)
    )

    @Test func theEventIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: .agentContext(Self.context)))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"event":"agent.context","payload":{"agentID":"h:a","context":{"usedTokens":1200,"windowTokens":200000},"sessionID":"h:s"},"seq":3,"type":"evt"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test func aContextWithoutAWindowKeepsItOut() throws {
        var context = Self.context
        context.context = ContextUsage(usedTokens: 5, windowTokens: nil)
        let json = String(decoding: try PercolatorJSON.encoder().encode(context), as: UTF8.self)
        #expect(json == #"{"agentID":"h:a","context":{"usedTokens":5},"sessionID":"h:s"}"#)
    }

    @Test func aPayloadWithoutTheAgentOrTheContextFailsToDecode() {
        for payload in [#"{"sessionID":"h:s","context":{"usedTokens":1}}"#, #"{"sessionID":"h:s","agentID":"h:a"}"#] {
            let json = #"{"event":"agent.context","payload":\#(payload),"seq":3,"type":"evt"}"#
            #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
        }
    }
}
