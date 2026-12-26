import Foundation
import Testing
@testable import PercolatorProtocol

/// Messages into a running turn on the wire and in the fold (216, #1512).
@Suite(.timeLimit(.minutes(1))) struct MidTurnDeliveryWireTests {
    private let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    private func encode(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func aPromptSaysWhereItGoes() throws {
        #expect(try encode(AgentPromptParams(agentID: agent, text: "t")) == #"{"agentID":"h:a","text":"t"}"#)
        #expect(try encode(AgentPromptParams(agentID: agent, text: "t", delivery: .now)) == #"{"agentID":"h:a","delivery":"now","text":"t"}"#)
        #expect(try decode(AgentPromptParams.self, #"{"agentID":"h:a","text":"t","delivery":"afterTurn"}"#).delivery == .afterTurn)
        // An unknown or malformed choice queues; it never fails the prompt.
        #expect(try decode(AgentPromptParams.self, #"{"agentID":"h:a","text":"t","delivery":"later"}"#).delivery == nil)
        #expect(try decode(AgentPromptParams.self, #"{"agentID":"h:a","text":"t","delivery":5}"#).delivery == nil)
        #expect(try encode(QueuedPromptTarget(agentID: agent, id: "q")) == #"{"agentID":"h:a","id":"q"}"#)
        #expect(try encode(QueuedPromptTarget(agentID: agent, id: "q", deliver: true)) == #"{"agentID":"h:a","deliver":true,"id":"q"}"#)
    }

    @Test func malformedMarksReadAsUnset() throws {
        let queued = try decode(QueuedPrompt.self, #"{"id":"q","text":"t","queuedAt":"1970-01-01T00:00:00.000Z","delivered":"yes","quickReply":3}"#)
        #expect(queued == QueuedPrompt(id: "q", text: "t", queuedAt: Date(timeIntervalSince1970: 0)))
        #expect(!queued.isDelivered)
        let message = try decode(UserMessage.self, #"{"id":"u","text":"t","midTurn":1.5,"quickReply":[]}"#)
        #expect(message == UserMessage(id: "u", text: "t", parentToolUseID: nil))
        #expect(message.startsTurn)
    }

    @Test func onlyATopLevelPromptNoTurnWasReadingStartsATurn() {
        #expect(UserMessage(id: "u", text: "t", parentToolUseID: nil).startsTurn)
        #expect(!UserMessage(id: "u", text: "t", parentToolUseID: nil, midTurn: true).startsTurn)
        #expect(!UserMessage(id: "u", text: "t", parentToolUseID: "tool").startsTurn)
        #expect(UserMessage(id: "u", text: "[Request interrupted by user]", parentToolUseID: nil).isInterruptMarker)
        #expect(!UserMessage(id: "u", text: "[Request] go", parentToolUseID: nil).isInterruptMarker)
    }

    @Test func aLongReplyIsCutOnACharacter() {
        let long = String(repeating: "é", count: QuickReply.maxTextBytes)
        let cut = QuickReply.capped(long)
        #expect(cut.utf8.count == QuickReply.maxTextBytes)
        #expect(long.hasPrefix(cut))
        #expect(QuickReply.capped("short") == "short")
    }

    @Test func aFullQueueWithRepliesStaysWithinItsEncodedBound() throws {
        let worst = String(repeating: "\u{1}", count: QuickReply.maxTextBytes)
        let items = (0..<PromptQueue.maxItems).map {
            QueuedPrompt(id: "\($0)", text: "", queuedAt: Date(timeIntervalSince1970: 0), delivered: true, quickReply: worst)
        }
        let size = try PercolatorJSON.encoder().encode(PromptQueue(items: items)).count
        #expect(size <= PromptQueue.maxEncodedBytes - PromptQueue.maxTotalTextBytes * 6)
    }

    @Test func aReadMessageLeavesTheQueueAsItsRowAppears() {
        var conversation = Conversation()
        let date = Date(timeIntervalSince1970: 0)
        conversation.apply(.queueChanged(PromptQueue(items: [
            QueuedPrompt(id: "a", text: "one", queuedAt: date, delivered: true), QueuedPrompt(id: "b", text: "two", queuedAt: date),
        ])))
        conversation.apply(.userMessage(UserMessage(id: "a", text: "one", parentToolUseID: nil, midTurn: true)))
        #expect(conversation.queue?.items.map(\.id) == ["b"])
        conversation.apply(.userMessage(UserMessage(id: "b", text: "two", parentToolUseID: nil)))
        #expect(conversation.queue == nil)
        #expect(conversation.items.count == 2)
    }

    @Test func aReplyLandsOnItsMessageAndALaterOneReplacesIt() {
        var conversation = Conversation()
        conversation.apply(.userMessage(UserMessage(id: "a", text: "one", parentToolUseID: nil, midTurn: true)))
        conversation.apply(.userMessage(UserMessage(id: "b", text: "two", parentToolUseID: nil)))
        conversation.apply(.quickReply(QuickReply(messageID: "a", text: "first")))
        conversation.apply(.quickReply(QuickReply(messageID: "a", text: "second")))
        conversation.apply(.quickReply(QuickReply(messageID: "gone", text: "nobody")))
        let replies = conversation.items.map { item -> String? in
            guard case .user(let message) = item else { return nil }
            return message.quickReply
        }
        #expect(replies == ["second", nil])
    }

    /// A command is a turn of its own, whatever its arguments; a path is a message.
    @Test(arguments: [
        ("hi", true), ("/compact", false), (" /compact keep names", false), ("/review\nthe last commit", false), ("/a:b-c", false),
        ("/usr/bin/env is missing", true), ("/", true), ("see /compact", true), ("", true),
    ])
    func onlyASlashCommandStaysOutOfATurn(text: String, takes: Bool) {
        #expect(PromptDelivery.takes(text) == takes)
    }
}
