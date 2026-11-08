import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PromptQueueTests {
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
    static let date = Date(timeIntervalSince1970: 1_000)

    static func prompt(_ id: String, _ text: String = "t") -> QueuedPrompt {
        QueuedPrompt(id: id, text: text, queuedAt: date)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func aPausedQueueRoundTrips() throws {
        let queue = PromptQueue(items: [Self.prompt("1", "one"), Self.prompt("2", "two")], paused: true)
        let data = try PercolatorJSON.encoder().encode(queue)
        #expect(try PercolatorJSON.decoder().decode(PromptQueue.self, from: data) == queue)
    }

    @Test func emptyObjectDecodesToAnEmptyUnpausedQueue() throws {
        let queue = try Self.decode(PromptQueue.self, "{}")
        #expect(queue == PromptQueue())
        #expect(queue.isEmpty)
        #expect(!queue.paused)
    }

    @Test func anItemMissingItsTextIsDroppedAndTheOthersStay() throws {
        let json = #"{"items":[{"id":"1","text":"a","queuedAt":"2026-10-30T10:00:00Z"},{"id":"2","queuedAt":"2026-10-30T10:00:00Z"},{"id":"3","text":"c","queuedAt":"2026-10-30T10:00:00Z"}],"paused":true}"#
        let queue = try Self.decode(PromptQueue.self, json)
        #expect(queue.items.map(\.id) == ["1", "3"])
        #expect(queue.paused)
    }

    @Test func itemsThatAreNotAListOrTheWrongTypeGiveAnEmptyQueue() throws {
        #expect(try Self.decode(PromptQueue.self, #"{"items":"x","paused":"y"}"#) == PromptQueue())
        #expect(try Self.decode(PromptQueue.self, #"{"items":[1,null,"a"]}"#) == PromptQueue())
    }

    @Test func moreThanMaxItemsKeepTheFirstMaxItems() throws {
        let items = (0..<25).map { Self.prompt("\($0)") }
        let data = try PercolatorJSON.encoder().encode(PromptQueue(items: items))
        let queue = try PercolatorJSON.decoder().decode(PromptQueue.self, from: data)
        #expect(queue.items.map(\.id) == (0..<PromptQueue.maxItems).map { "\($0)" })
    }

    @Test func roomCountsItemsAndTextBytes() {
        let half = String(repeating: "é", count: PromptQueue.maxTotalTextBytes / 4)
        var queue = PromptQueue(items: [Self.prompt("1", half)])
        #expect(queue.textBytes == PromptQueue.maxTotalTextBytes / 2)
        #expect(queue.hasRoom(for: half))
        queue.items.append(Self.prompt("2", half))
        #expect(queue.textBytes == PromptQueue.maxTotalTextBytes)
        #expect(!queue.hasRoom(for: "x"))
        #expect(queue.hasRoom(for: "") == true)
        let full = PromptQueue(items: (0..<PromptQueue.maxItems).map { Self.prompt("\($0)") })
        #expect(!full.hasRoom(for: ""))
    }

    @Test func anItemPastTheTextBudgetIsDroppedAndLaterOnesThatFitStay() throws {
        let big = String(repeating: "a", count: PromptQueue.maxTotalTextBytes - 10)
        let items = [Self.prompt("1", big), Self.prompt("2", String(repeating: "b", count: 11)), Self.prompt("3", "0123456789")]
        let data = try PercolatorJSON.encoder().encode(PromptQueue(items: items, paused: true))
        let queue = try PercolatorJSON.decoder().decode(PromptQueue.self, from: data)
        #expect(queue.items.map(\.id) == ["1", "3"])
        #expect(queue.textBytes == PromptQueue.maxTotalTextBytes)
        #expect(queue.paused)
        // One item over the whole budget is dropped alone.
        let huge = [Self.prompt("1", big + String(repeating: "c", count: 11)), Self.prompt("2", "small")]
        let decoded = try PercolatorJSON.decoder().decode(PromptQueue.self, from: try PercolatorJSON.encoder().encode(PromptQueue(items: huge)))
        #expect(decoded.items.map(\.id) == ["2"])
    }

    @Test func anItemWithAnOverlongIDIsDropped() throws {
        let long = String(repeating: "x", count: PromptQueue.maxIDBytes + 1)
        let items = [Self.prompt(long), Self.prompt(String(repeating: "y", count: PromptQueue.maxIDBytes))]
        let data = try PercolatorJSON.encoder().encode(PromptQueue(items: items))
        #expect(try PercolatorJSON.decoder().decode(PromptQueue.self, from: data).items.map(\.id) == [items[1].id])
    }

    /// The fullest queue the limits allow, every byte of it escaped, encodes within `maxEncodedBytes`, which leaves room
    /// for the conversation window (4 MiB) in one frame.
    @Test func theWorstCaseQueueEncodesWithinMaxEncodedBytes() throws {
        let perItem = PromptQueue.maxTotalTextBytes / PromptQueue.maxItems
        let id = String(repeating: "\u{01}", count: PromptQueue.maxIDBytes)
        let items = (0..<PromptQueue.maxItems).map { index in
            QueuedPrompt(id: String(id.dropLast(2)) + String(format: "%02d", index), text: String(repeating: "\u{01}", count: perItem), queuedAt: Self.date)
        }
        let queue = PromptQueue(items: items, paused: true)
        let data = try PercolatorJSON.encoder().encode(queue)
        #expect(data.count <= PromptQueue.maxEncodedBytes)
        #expect(try PercolatorJSON.decoder().decode(PromptQueue.self, from: data) == queue)
        #expect(PromptQueue.maxEncodedBytes + 4 * 1024 * 1024 < FrameCodec.maxFrameLength * 3 / 4)
    }

    @Test func queueChangedSetsAndClearsTheConversationQueue() {
        var conversation = Conversation()
        let queue = PromptQueue(items: [Self.prompt("1")])
        conversation.apply(.queueChanged(queue))
        #expect(conversation.queue == queue)
        conversation.apply(.queueChanged(PromptQueue(items: [], paused: true)))
        #expect(conversation.queue == nil)
    }

    @Test func conversationClearedDropsTheQueue() {
        var conversation = Conversation(queue: PromptQueue(items: [Self.prompt("1")]))
        conversation.apply(.conversationCleared)
        #expect(conversation.queue == nil)
    }

    @Test func aSnapshotWithoutQueueDecodes() throws {
        let conversation = try Self.decode(Conversation.self, #"{"items":[]}"#)
        #expect(conversation.queue == nil)
    }

    @Test func aMalformedQueueInASnapshotIsIgnoredAndAnEmptyOneIsNil() throws {
        #expect(try Self.decode(Conversation.self, #"{"queue":"x"}"#).queue == nil)
        #expect(try Self.decode(Conversation.self, #"{"queue":{"items":[],"paused":true}}"#).queue == nil)
    }

    @Test func aQueueInASnapshotRoundTrips() throws {
        let conversation = Conversation(queue: PromptQueue(items: [Self.prompt("1")], paused: true))
        let data = try PercolatorJSON.encoder().encode(conversation)
        #expect(try PercolatorJSON.decoder().decode(Conversation.self, from: data).queue == conversation.queue)
    }

    @Test func queueChangedEventRoundTrips() throws {
        let event = AgentEvent.queueChanged(PromptQueue(items: [Self.prompt("1")], paused: true))
        let data = try PercolatorJSON.encoder().encode(event)
        #expect(try PercolatorJSON.decoder().decode(AgentEvent.self, from: data) == event)
        #expect(event.kind == "queueChanged")
    }

    @Test func aQueueChangedEventWithoutAPayloadIsUnrecognized() throws {
        let event = try Self.decode(AgentEvent.self, #"{"type":"queueChanged"}"#)
        guard case .unrecognized = event else {
            Issue.record("expected unrecognized, got \(event)")
            return
        }
    }

    @Test func queueRequestsRoundTripThroughTheEnvelope() throws {
        let target = QueuedPromptTarget(agentID: Self.agent, id: "q1")
        let requests: [Request] = [.agentQueueSendNow(target), .agentQueueCancel(target), .agentQueueTake(target)]
        for request in requests {
            let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 5, request))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 5, request))
        }
        #expect(requests.map(\.method) == ["agent.queueSendNow", "agent.queueCancel", "agent.queueTake"])
    }

    @Test func aQueueRequestWithoutAnIDFailsToDecode() {
        let json = #"{"type":"req","id":1,"method":"agent.queueTake","params":{"agentID":"h:a"}}"#
        #expect(throws: (any Error).self) { try Self.decode(Envelope.self, json) }
    }

    @Test func queueTakenRoundTrips() throws {
        let envelope = Envelope.response(id: 2, .queueTaken(QueueTaken(text: "hi")))
        let data = try PercolatorJSON.encoder().encode(envelope)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
    }

    @Test func aFullQueueWithMaxAttachmentsStaysWithinMaxEncodedBytes() throws {
        let id = AttachmentID(rawValue: String(repeating: "f", count: 64))!
        let info = AttachmentInfo(
            id: id, name: String(repeating: "\u{1}", count: AttachmentLimits.maxNameBytes), kind: .file,
            mimeType: String(repeating: "\u{1}", count: AttachmentLimits.maxMimeTypeBytes), size: .max
        )
        let attachments = (1...AttachmentLimits.maxPerPrompt).map { PromptAttachment(number: $0 * 1_000_000, id: id, info: info) }
        let perItem = PromptQueue.maxTotalTextBytes / PromptQueue.maxItems
        let items = (0..<PromptQueue.maxItems).map { index in
            QueuedPrompt(
                id: String(repeating: "\u{1}", count: PromptQueue.maxIDBytes - String(index).count) + String(index),
                text: String(repeating: "\u{1}", count: perItem), queuedAt: Self.date, attachments: attachments
            )
        }
        #expect(try PercolatorJSON.encoder().encode(PromptQueue(items: items)).count <= PromptQueue.maxEncodedBytes)
    }
}
