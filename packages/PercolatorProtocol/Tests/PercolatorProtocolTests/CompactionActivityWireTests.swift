import Foundation
import Testing
@testable import PercolatorProtocol

/// 128 (#910): `compaction` events say a conversation is being compacted (`active` + when it began) and fold into
/// `Conversation.compaction`, never into `items`. Tolerant decode; the field is omitted while nil.
@Suite(.timeLimit(.minutes(1))) struct CompactionActivityWireTests {
    private let began = Date(timeIntervalSince1970: 1_700_000_000)

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(raw.utf8))
    }

    @Test func eventGoldenJSONRoundTrips() throws {
        let started = AgentEvent.compaction(CompactionActivity(active: true, startedAt: began))
        let startedGolden = #"{"type":"compaction","value":{"active":true,"startedAt":"2023-11-14T22:13:20.000Z"}}"#
        #expect(try json(started) == startedGolden)
        #expect(try decode(AgentEvent.self, startedGolden) == started)
        let ended = AgentEvent.compaction(CompactionActivity(active: false))
        #expect(try json(ended) == #"{"type":"compaction","value":{"active":false}}"#)
        #expect(try decode(AgentEvent.self, #"{"type":"compaction","value":{"active":false}}"#) == ended)
    }

    @Test func aMalformedStartIsTolerantAndAMissingFlagIsUnrecognized() throws {
        let raw = #"{"type":"compaction","value":{"active":true,"startedAt":"yesterday"}}"#
        #expect(try decode(AgentEvent.self, raw) == .compaction(CompactionActivity(active: true)))
        guard case .unrecognized = try decode(AgentEvent.self, #"{"type":"compaction","value":{"startedAt":"2023-11-14T22:13:20.000Z"}}"#)
        else { Issue.record("expected unrecognized"); return }
    }

    @Test func conversationOmitsAnIdleFieldAndDecodesAnOlderOrMalformedOne() throws {
        #expect(try !json(Conversation()).contains("compaction"))
        let busy = Conversation(compaction: CompactionActivity(active: true, startedAt: began))
        #expect(try decode(Conversation.self, json(busy)).compaction == busy.compaction)
        #expect(try decode(Conversation.self, "{}").compaction == nil)
        #expect(try decode(Conversation.self, #"{"compaction":[1]}"#).compaction == nil)
    }

    @Test func compactionFoldsBesideTheItems() {
        var conversation = Conversation()
        conversation.apply(.compaction(CompactionActivity(active: true, startedAt: began)))
        #expect(conversation.items.isEmpty)
        #expect(conversation.compaction == CompactionActivity(active: true, startedAt: began))
        conversation.apply(.compaction(CompactionActivity(active: false)))
        #expect(conversation.compaction == nil)
    }

    @Test(arguments: [
        AgentEvent.turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)),
        .processExited(ProcessExit(status: 1, signaled: false, message: nil)),
        .conversationCleared,
    ])
    func theTurnEndingClearsIt(_ end: AgentEvent) {
        var conversation = Conversation()
        conversation.apply(.compaction(CompactionActivity(active: true, startedAt: began)))
        conversation.apply(end)
        #expect(conversation.compaction == nil)
    }
}
