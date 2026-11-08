import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct AgentNoticeTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func decodesWithoutIDAndSentAt() throws {
        let notice = try decode(AgentNotice.self, #"{"level":"warning","text":"careful"}"#)
        #expect(notice == AgentNotice(level: .warning, text: "careful"))
        #expect(notice.id == nil && notice.sentAt == nil)
    }

    @Test(arguments: ["notice", "fatal", ""])
    func unknownLevelStringIsInfo(_ level: String) throws {
        let notice = try decode(AgentNotice.self, #"{"level":"\#(level)","text":"t"}"#)
        #expect(notice.level == .info)
    }

    @Test func encodesRawLevelAndOmitsNilFields() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(AgentNotice(level: .error, text: "x")), as: UTF8.self)
        #expect(json == #"{"level":"error","text":"x"}"#)
    }

    @Test func nonStringLevelDecodesEventAndItemAsUnrecognized() throws {
        let json = #"{"type":"notice","value":{"level":3,"text":"t"}}"#
        guard case .unrecognized = try decode(AgentEvent.self, json) else { Issue.record("expected unrecognized"); return }
        guard case .unrecognized = try decode(ConversationItem.self, json) else { Issue.record("expected unrecognized item"); return }
        #expect(throws: (any Error).self) { try decode(AgentNotice.self, #"{"level":3,"text":"t"}"#) }
    }

    @Test func missingTextDecodesEventAndItemAsUnrecognized() throws {
        let json = #"{"type":"notice","value":{"level":"warning"}}"#
        guard case .unrecognized = try decode(AgentEvent.self, json) else { Issue.record("expected unrecognized"); return }
        guard case .unrecognized = try decode(ConversationItem.self, json) else { Issue.record("expected unrecognized item"); return }
    }

    @Test func providerLevelMapping() {
        #expect(AgentNoticeLevel(provider: "warning") == .warning)
        #expect(AgentNoticeLevel(provider: "warn") == .warning)
        #expect(AgentNoticeLevel(provider: "error") == .error)
        #expect(AgentNoticeLevel(provider: "notice") == .info)
        #expect(AgentNoticeLevel(provider: nil) == .info)
    }

    @Test func eventWireFormat() throws {
        let event = AgentEvent.notice(AgentNotice(id: "u", level: .info, text: "t"))
        let json = String(decoding: try PercolatorJSON.encoder().encode(event), as: UTF8.self)
        #expect(json == #"{"type":"notice","value":{"id":"u","level":"info","text":"t"}}"#)
    }

    @Test func conversationAppliesNoticeAndClearDropsIt() throws {
        var conversation = Conversation()
        let notice = AgentNotice(id: "n", level: .warning, text: "w")
        conversation.apply(.notice(notice))
        #expect(conversation.items == [.notice(notice)])
        let data = try PercolatorJSON.encoder().encode(conversation)
        #expect(try PercolatorJSON.decoder().decode(Conversation.self, from: data) == conversation)
        conversation.apply(.conversationCleared)
        #expect(conversation.items.isEmpty)
    }
}
