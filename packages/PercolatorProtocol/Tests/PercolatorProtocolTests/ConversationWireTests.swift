import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ConversationWireTests {
    static let agent = AgentID(host: HostID(rawValue: "studio"), local: "a1")
    static func user(_ id: String) -> ConversationItem { .user(UserMessage(id: id, text: id, parentToolUseID: nil)) }

    func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test func snapshotCarriesItsWindowPosition() throws {
        let snapshot = ConversationSnapshot(
            agentID: Self.agent, conversation: Conversation(items: [Self.user("u7")], baseIndex: 7), seq: 3, hasMore: true
        )
        #expect(snapshot.firstIndex == 7)
        let text = try json(snapshot)
        #expect(text.contains(#""firstIndex":7"#))
        #expect(text.contains(#""hasMore":true"#))
        let decoded = try roundTrip(snapshot)
        #expect(decoded == snapshot)
        #expect(decoded.conversation.baseIndex == 7)
    }

    @Test func snapshotCarriesSessionInfoWithEffort() throws {
        let info = AgentSessionInfo(conversationID: "c", model: "haiku", cwd: "/w", permissionMode: "auto", slashCommands: [], agentVersion: "2", effort: "high")
        let snapshot = ConversationSnapshot(agentID: Self.agent, conversation: Conversation(info: info, items: [Self.user("u")]), seq: 1)
        let decoded = try roundTrip(snapshot)
        #expect(decoded == snapshot)
        #expect(decoded.conversation.info?.effort == "high")
    }

    @Test func anOlderSnapshotDecodesAsTheWholeConversation() throws {
        let json = #"{"agentID":"studio:a1","conversation":{"items":[]},"seq":3}"#
        let snapshot = try PercolatorJSON.decoder().decode(ConversationSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.firstIndex == 0)
        #expect(!snapshot.hasMore)
    }

    @Test func conversationsDoNotEncodeTheirBaseIndex() throws {
        let text = try json(Conversation(items: [Self.user("u")], baseIndex: 3))
        #expect(!text.contains("baseIndex"))
    }

    @Test func historyRequestGoldenAndPageRoundTrip() throws {
        let request = Envelope.request(id: 5, .agentHistory(AgentHistoryParams(agentID: Self.agent, before: 40, limit: 20)))
        #expect(try json(request) == #"{"id":5,"method":"agent.history","params":{"agentID":"studio:a1","before":40,"limit":20},"type":"req"}"#)
        #expect(try roundTrip(request) == request)

        let result = ToolResult(toolUseID: "t1", content: "ok", isError: false, truncated: false)
        let page = AgentHistoryPage(agentID: Self.agent, firstIndex: 20, items: [Self.user("u20")], toolResults: ["t1": result], hasMore: true)
        let response = Envelope.response(id: 5, .history(page))
        #expect(try roundTrip(response) == response)
    }

    @Test func aPageWithoutOptionalFieldsDecodes() throws {
        let json = #"{"agentID":"studio:a1","firstIndex":0,"items":[]}"#
        let page = try PercolatorJSON.decoder().decode(AgentHistoryPage.self, from: Data(json.utf8))
        #expect(page.toolResults.isEmpty)
        #expect(!page.hasMore)
    }

    @Test func streamOnlyEventsHaveGoldenForms() throws {
        let truncated = AgentEvent.truncated(TruncatedEvent(kind: "blockDelta", size: 17_000_000))
        #expect(try json(truncated) == #"{"type":"truncated","value":{"kind":"blockDelta","size":17000000}}"#)
        #expect(try roundTrip(truncated) == truncated)
        let dropped = AgentEvent.streamDropped(StreamDrop(reason: "slow"))
        #expect(try json(dropped) == #"{"type":"streamDropped","value":{"reason":"slow"}}"#)
        #expect(try roundTrip(dropped) == dropped)
        #expect(truncated.kind == "truncated")
        #expect(AgentEvent.blockDelta(BlockDelta(messageID: "m", index: 0, kind: .text, text: "")).kind == "blockDelta")
    }

    @Test func foldingMarksATruncatedEventAndIgnoresADrop() {
        var conversation = Conversation()
        conversation.apply(.streamDropped(StreamDrop(reason: "slow")))
        #expect(conversation.items.isEmpty)
        conversation.apply(.truncated(TruncatedEvent(kind: "assistantBlocks", size: 20_000_000)))
        #expect(conversation.items == [.unrecognized(.object([
            "type": .string("truncated"), "kind": .string("assistantBlocks"), "size": .number(20_000_000),
        ]))])
    }

    @Test func prependingAPageLowersTheBaseAndKeepsNewerResults() {
        let newer = ToolResult(toolUseID: "t1", content: "new", isError: false, truncated: false)
        let older = ToolResult(toolUseID: "t1", content: "old", isError: false, truncated: false)
        let other = ToolResult(toolUseID: "t0", content: "zero", isError: false, truncated: false)
        var conversation = Conversation(items: [Self.user("u2")], toolResults: ["t1": newer], baseIndex: 2)
        conversation.prepend([Self.user("u0"), Self.user("u1")], toolResults: ["t1": older, "t0": other])
        #expect(conversation.baseIndex == 0)
        #expect(conversation.items == [Self.user("u0"), Self.user("u1"), Self.user("u2")])
        #expect(conversation.toolResults == ["t1": newer, "t0": other])
    }

    /// A daemon that loaded only the recent part of a transcript first puts the older part at negative indices (#648),
    /// so a page may reach below index 0 (#781).
    @Test func aPageLongerThanTheBaseTakesTheBaseBelowZero() {
        var conversation = Conversation(items: [Self.user("u1")], baseIndex: 1)
        conversation.prepend([Self.user("a"), Self.user("b"), Self.user("u0")], toolResults: [:])
        #expect(conversation.baseIndex == -2)
        #expect(conversation.items == [Self.user("a"), Self.user("b"), Self.user("u0"), Self.user("u1")])
    }
}
