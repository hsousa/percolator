import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #647: consecutive deltas of one block queued behind a busy consumer go out as one event.
@Suite(.timeLimit(.minutes(1))) struct ConversationDeltaMergeTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    static func delta(_ seq: UInt64, _ text: String, message: String = "m", index: Int = 0, kind: BlockDelta.Kind = .text) -> AgentStreamEvent {
        AgentStreamEvent(agentID: agent, seq: seq, event: .blockDelta(BlockDelta(messageID: message, index: index, kind: kind, text: text)))
    }

    static func make(capacity: Int = 16) -> (HubSubscriber<AgentStreamEvent>, AsyncStream<AgentStreamEvent>) {
        HubSubscriber<AgentStreamEvent>.make(capacity: capacity, merge: ConversationHub.mergeDelta)
    }

    static func drain(_ subscriber: HubSubscriber<AgentStreamEvent>, _ stream: AsyncStream<AgentStreamEvent>) async -> [AgentStreamEvent] {
        subscriber.finish()
        var events: [AgentStreamEvent] = []
        for await event in stream { events.append(event) }
        return events
    }

    @Test func queuedDeltasOfOneBlockMergeIntoOneEventWithTheNewestSeq() async {
        let (subscriber, stream) = Self.make()
        for (seq, text) in zip(UInt64(1)..., ["a", "b", "c"]) {
            #expect(subscriber.deliver(Self.delta(seq, text)) == .delivered)
        }
        #expect(await Self.drain(subscriber, stream) == [Self.delta(3, "abc")])
    }

    @Test func aParkedConsumerGetsEachDeltaUnmerged() async {
        let (subscriber, stream) = Self.make()
        let consumer = Task {
            var events: [AgentStreamEvent] = []
            for await event in stream {
                events.append(event)
                if events.count == 2 { break }
            }
            return events
        }
        #expect(await waitFor { subscriber.hasWaiter })
        #expect(subscriber.deliver(Self.delta(1, "a")) == .delivered)
        #expect(await waitFor { subscriber.hasWaiter })
        #expect(subscriber.deliver(Self.delta(2, "b")) == .delivered)
        #expect(await untilCancelled(consumer) == [Self.delta(1, "a"), Self.delta(2, "b")])
    }

    @Test func anotherBlockKindMessageOrAnEventBetweenStopsTheMerge() async {
        let (subscriber, stream) = Self.make()
        let started = AgentStreamEvent(agentID: Self.agent, seq: 7, event: .messageStarted(MessageStart(messageID: "n", parentToolUseID: nil)))
        let delivered = [
            Self.delta(1, "a"),
            Self.delta(2, "b", index: 1),
            Self.delta(3, "c", index: 1, kind: .thinking),
            Self.delta(4, "d", message: "n", index: 1, kind: .thinking),
            Self.delta(5, "e", message: "n", index: 1, kind: .thinking),
            started,
            Self.delta(8, "f", message: "n", index: 1, kind: .thinking),
        ]
        for event in delivered { #expect(subscriber.deliver(event) == .delivered) }
        #expect(await Self.drain(subscriber, stream) == [
            Self.delta(1, "a"),
            Self.delta(2, "b", index: 1),
            Self.delta(3, "c", index: 1, kind: .thinking),
            Self.delta(5, "de", message: "n", index: 1, kind: .thinking),
            started,
            Self.delta(8, "f", message: "n", index: 1, kind: .thinking),
        ])
    }

    @Test func aMergedDeltaStopsGrowingAtTheCap() async {
        let cap = ConversationHub.maxMergedDeltaBytes
        let (subscriber, stream) = Self.make()
        let fits = String(repeating: "x", count: cap - 2)
        #expect(subscriber.deliver(Self.delta(1, fits)) == .delivered)
        #expect(subscriber.deliver(Self.delta(2, "é")) == .delivered)
        // Full at exactly the cap (é is two UTF-8 bytes): the next delta starts a new event.
        #expect(subscriber.deliver(Self.delta(3, "y")) == .delivered)
        #expect(await Self.drain(subscriber, stream) == [Self.delta(2, fits + "é"), Self.delta(3, "y")])
    }

    /// `capacity` still counts events: a stuck consumer is cut off after as many deltas as before merging.
    @Test func aMergedEventCountsEveryDeltaItHoldsTowardTheCapacity() async {
        let (subscriber, stream) = Self.make(capacity: 4)
        for seq in UInt64(1) ... 4 {
            #expect(subscriber.deliver(Self.delta(seq, "z")) == .delivered)
        }
        withExtendedLifetime(stream) {
            #expect(subscriber.deliver(Self.delta(5, "z")) == .overflowed)
        }
    }

    @Test func readingAMergedEventFreesEveryDeltaItHeld() async {
        let (subscriber, stream) = Self.make(capacity: 4)
        for seq in UInt64(1) ... 4 {
            #expect(subscriber.deliver(Self.delta(seq, "z")) == .delivered)
        }
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == Self.delta(4, "zzzz"))
        for seq in UInt64(5) ... 8 {
            #expect(subscriber.deliver(Self.delta(seq, "y")) == .delivered)
        }
        #expect(subscriber.deliver(Self.delta(9, "y")) == .overflowed)
    }

    @Test func withoutAMergeRuleDeltasStaySeparate() async {
        let (subscriber, stream) = HubSubscriber<AgentStreamEvent>.make(capacity: 4)
        #expect(subscriber.deliver(Self.delta(1, "a")) == .delivered)
        #expect(subscriber.deliver(Self.delta(2, "b")) == .delivered)
        #expect(await Self.drain(subscriber, stream) == [Self.delta(1, "a"), Self.delta(2, "b")])
    }

    /// A long reply streamed to a subscriber that reads only at the end.
    static func publishLongReply(to hub: ConversationHub) -> Int {
        var events: [AgentEvent] = [
            .messageStarted(MessageStart(messageID: "m", parentToolUseID: nil)),
            .blockStarted(BlockStart(messageID: "m", index: 0, block: .thinking(""))),
        ]
        events += (0 ..< 300).map { .blockDelta(BlockDelta(messageID: "m", index: 0, kind: .thinking, text: "t\($0) ")) }
        events.append(.blockStarted(BlockStart(messageID: "m", index: 1, block: .text(""))))
        events += (0 ..< 3000).map { .blockDelta(BlockDelta(messageID: "m", index: 1, kind: .text, text: "word\($0) ✓ ")) }
        for event in events { hub.publish(event, for: agent) }
        return events.count
    }

    @Test func aSlowSubscriberFoldsToTheHubsConversationWithFewerEvents() async {
        let hub = ConversationHub()
        let (snapshot, stream) = hub.subscribe(Self.agent)
        let published = Self.publishLongReply(to: hub)
        let expected = hub.conversation(Self.agent)
        hub.remove(Self.agent)
        var conversation = snapshot.conversation
        var received: [AgentStreamEvent] = []
        for await event in stream {
            conversation.apply(event.event)
            received.append(event)
        }
        #expect(conversation == expected)
        #expect(received.last?.seq == UInt64(published))
        // The message start, two block starts and one merged delta per block.
        #expect(received.count == 5)
    }

    /// Records sends; the first one waits until `release()`, like a socket whose peer is slow to read.
    final class SlowFirstSendTransport: FrameTransport, @unchecked Sendable {
        let frames = AsyncThrowingStream<Frame, any Error> { _ in }
        private let lock = NSLock()
        private var sentFrames: [Frame] = []
        private var entered = 0
        private let (gate, opener) = AsyncStream.makeStream(of: Void.self)

        var sent: [Frame] { lock.withLock { sentFrames } }
        var sendsEntered: Int { lock.withLock { entered } }
        func release() { opener.finish() }
        func start() async throws {}
        func cancel() {}

        func send(_ frame: Frame) async throws {
            let first = lock.withLock {
                entered += 1
                return entered == 1
            }
            if first { for await _ in gate {} }
            lock.withLock { sentFrames.append(frame) }
        }
    }

    @Test func deltasPublishedWhileASendIsInFlightGoOutAsOneFrame() async throws {
        let hub = ConversationHub()
        let (_, events) = hub.subscribe(Self.agent)
        let transport = SlowFirstSendTransport()
        let forwarder = Task { await DaemonServer.forward(events, of: Self.agent, after: 0, on: transport) }
        hub.publish(.blockDelta(BlockDelta(messageID: "m", index: 0, kind: .text, text: "a")), for: Self.agent)
        #expect(await waitFor { transport.sendsEntered == 1 })
        for text in ["b", "c", "d"] {
            hub.publish(.blockDelta(BlockDelta(messageID: "m", index: 0, kind: .text, text: text)), for: Self.agent)
        }
        transport.release()
        #expect(await waitFor { transport.sent.count == 2 })
        hub.remove(Self.agent)
        _ = await untilCancelled(forwarder)
        let sent = try transport.sent.map { try Envelope(frame: $0) }
        #expect(sent.count == 3)
        #expect(sent.prefix(2) == [.stream(Self.delta(1, "a")), .stream(Self.delta(4, "bcd"))])
    }
}
