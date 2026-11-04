import Dispatch
import Foundation
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorCore

/// The time limit turns a hung `drain` (a lost wake-up or end) into a failure instead of a stuck CI job.
@Suite(.timeLimit(.minutes(1)))
struct TerminalOutputHubTests {
    static let host = HostID(rawValue: "h")
    static let id = TerminalID(host: host, local: "t1")

    /// Drains `subscriber` until at least `byteCount` bytes arrived or it ended; returns every delivery.
    static func collect(_ subscriber: TerminalSubscriber, until byteCount: Int) async -> [TerminalDelivery] {
        var deliveries: [TerminalDelivery] = []
        var total = 0
        await subscriber.drain(maxChunk: TerminalData.maxChunk) { delivery in
            deliveries.append(delivery)
            if case .bytes(_, let data) = delivery { total += data.count }
            if total >= byteCount { subscriber.cancel() }
        }
        return deliveries
    }

    static func bytes(_ deliveries: [TerminalDelivery]) -> Data {
        deliveries.reduce(into: Data()) { out, delivery in
            if case .bytes(_, let data) = delivery { out.append(data) }
        }
    }

    @Test func replayThenLiveContiguous() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id, capacity: 1024)
        hub.append(Data("hello ".utf8), to: Self.id)
        let replay = try #require(hub.subscribe(Self.id))
        #expect(replay.replayStart == 0)
        #expect(replay.replay == Data("hello ".utf8))
        #expect(replay.replayEnd == 6)
        hub.append(Data("wor".utf8), to: Self.id)
        hub.append(Data("ld".utf8), to: Self.id)
        replay.subscriber.signal()
        let deliveries = await Self.collect(replay.subscriber, until: 5)
        #expect(Self.bytes(deliveries) == Data("world".utf8))
        var expectedStart: UInt64 = 6
        for case .bytes(let start, let data) in deliveries {
            #expect(start == expectedStart)
            expectedStart += UInt64(data.count)
        }
    }

    @Test func seededChannel() throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id, capacity: 4, endOffset: 100, seed: Data([1, 2, 3, 4, 5, 6]))
        let snapshot = try #require(hub.snapshot(Self.id))
        #expect(snapshot.endOffset == 106)
        #expect(snapshot.data == Data([3, 4, 5, 6]))
        let replay = try #require(hub.subscribe(Self.id))
        #expect(replay.replayStart == 102)
        #expect(replay.replayEnd == 106)
    }

    @Test func coalescesPendingBytes() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        let replay = try #require(hub.subscribe(Self.id))
        for i in 0 ..< 1000 { hub.append(Data([UInt8(i % 256)]), to: Self.id) }
        replay.subscriber.signal()
        let deliveries = await Self.collect(replay.subscriber, until: 1000)
        #expect(deliveries.count < 1000)
        #expect(Self.bytes(deliveries) == Data((0 ..< 1000).map { UInt8($0 % 256) }))
    }

    @Test func chunksRespectMaxChunk() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        let replay = try #require(hub.subscribe(Self.id))
        hub.append(Data(repeating: 7, count: 100), to: Self.id)
        replay.subscriber.signal()
        var sizes: [Int] = []
        var starts: [UInt64] = []
        await replay.subscriber.drain(maxChunk: 30) { delivery in
            if case .bytes(let start, let data) = delivery {
                starts.append(start)
                sizes.append(data.count)
                if sizes.reduce(0, +) >= 100 { replay.subscriber.cancel() }
            }
        }
        #expect(sizes == [30, 30, 30, 10])
        #expect(starts == [0, 30, 60, 90])
    }

    @Test func replayAndLiveHaveNoGapUnderConcurrentWriter() async throws {
        let total = 20000
        let hub = TerminalOutputHub()
        hub.open(Self.id, capacity: total)
        let progress = Atomic<Int>(0)
        let expected = Data((0 ..< total).map { UInt8($0 % 251) })
        let writer = Task.detached {
            for i in 0 ..< total {
                hub.append(Data([UInt8(i % 251)]), to: Self.id)
                progress.store(i + 1, ordering: .relaxed)
            }
        }
        while progress.load(ordering: .relaxed) < 1000 { await Task.yield() }
        let replay = try #require(hub.subscribe(Self.id, pendingLimit: total))
        var received = replay.replay
        #expect(replay.replayStart == 0)
        // The writer may already be done, leaving nothing live to wait for.
        let live = received.count < total ? await Self.collect(replay.subscriber, until: total - received.count) : []
        var next = replay.replayEnd
        for case .bytes(let start, let data) in live {
            #expect(start == next)
            next += UInt64(data.count)
        }
        received.append(Self.bytes(live))
        await writer.value
        #expect(received == expected)
    }

    @Test func overflowEndsSlowSubscriberOnly() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        let slow = try #require(hub.subscribe(Self.id, pendingLimit: 8))
        let fast = try #require(hub.subscribe(Self.id))
        #expect(hub.subscriberCount(Self.id) == 2)
        hub.append(Data(repeating: 1, count: 16), to: Self.id)
        #expect(hub.subscriberCount(Self.id) == 1)
        var slowDeliveries: [TerminalDelivery] = []
        await slow.subscriber.drain(maxChunk: 100) { slowDeliveries.append($0) }
        #expect(slowDeliveries == [.ended(.overflow)])
        hub.append(Data([2]), to: Self.id)
        let fastDeliveries = await Self.collect(fast.subscriber, until: 17)
        #expect(Self.bytes(fastDeliveries).count == 17)
    }

    @Test func finishDeliversRemainingThenEnded() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        let replay = try #require(hub.subscribe(Self.id))
        hub.append(Data("abc".utf8), to: Self.id)
        hub.finish(Self.id, .exited)
        var deliveries: [TerminalDelivery] = []
        await replay.subscriber.drain(maxChunk: 100) { deliveries.append($0) }
        #expect(deliveries == [.bytes(start: 0, Data("abc".utf8)), .ended(.exited)])
        #expect(hub.subscriberCount(Self.id) == 0)
        // Appends after finish are ignored.
        hub.append(Data("zzz".utf8), to: Self.id)
        #expect(hub.snapshot(Self.id)?.data == Data("abc".utf8))
    }

    @Test func subscribeAfterFinishReplaysThenEnds() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        hub.append(Data("abc".utf8), to: Self.id)
        hub.finish(Self.id, .exited)
        let replay = try #require(hub.subscribe(Self.id))
        #expect(replay.replay == Data("abc".utf8))
        replay.subscriber.signal()
        var deliveries: [TerminalDelivery] = []
        await replay.subscriber.drain(maxChunk: 100) { deliveries.append($0) }
        #expect(deliveries == [.ended(.exited)])
    }

    @Test func reopenEndsOldSubscribersAndStartsFresh() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        hub.append(Data("old".utf8), to: Self.id)
        let old = try #require(hub.subscribe(Self.id))
        #expect(hub.subscriberCount(Self.id) == 1)
        hub.open(Self.id)
        var deliveries: [TerminalDelivery] = []
        await old.subscriber.drain(maxChunk: 100) { deliveries.append($0) }
        #expect(deliveries == [.ended(.closed)])
        let snapshot = try #require(hub.snapshot(Self.id))
        #expect(snapshot.data.isEmpty)
        #expect(snapshot.endOffset == 0)
        #expect(hub.subscriberCount(Self.id) == 0)
        let fresh = try #require(hub.subscribe(Self.id))
        #expect(fresh.replay.isEmpty)
        #expect(fresh.replayEnd == 0)
    }

    @Test func removeEndsSubscribersClosedAndForgetsChannel() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        let replay = try #require(hub.subscribe(Self.id))
        hub.remove(Self.id)
        var deliveries: [TerminalDelivery] = []
        await replay.subscriber.drain(maxChunk: 100) { deliveries.append($0) }
        #expect(deliveries == [.ended(.closed)])
        #expect(hub.subscribe(Self.id) == nil)
        #expect(hub.snapshot(Self.id) == nil)
    }

    @Test func unsubscribeCancelsDrain() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        let replay = try #require(hub.subscribe(Self.id))
        hub.unsubscribe(replay.subscriber, from: Self.id)
        #expect(hub.subscriberCount(Self.id) == 0)
        var deliveries: [TerminalDelivery] = []
        await replay.subscriber.drain(maxChunk: 100) { deliveries.append($0) }
        #expect(deliveries.isEmpty)
    }

    @Test func concurrentAppendSubscribeUnsubscribeDoesNotDeadlock() async throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id, capacity: 4096)
        // A long-lived subscriber with room for everything must see every byte once, in order.
        let watcher = try #require(hub.subscribe(Self.id, pendingLimit: 1 << 20))
        await Task.detached {
            DispatchQueue.concurrentPerform(iterations: 16) { worker in
                if worker < 8 {
                    for i in 0 ..< 2000 { hub.append(Data([UInt8(i % 256)]), to: Self.id) }
                } else {
                    for _ in 0 ..< 500 {
                        if let replay = hub.subscribe(Self.id, pendingLimit: 64) {
                            replay.subscriber.signal()
                            hub.unsubscribe(replay.subscriber, from: Self.id)
                        }
                    }
                }
            }
        }.value
        hub.finish(Self.id, .exited)
        #expect(hub.subscriberCount(Self.id) == 0)
        #expect(hub.snapshot(Self.id)?.endOffset == 16000)
        var deliveries: [TerminalDelivery] = []
        await watcher.subscriber.drain(maxChunk: 100) { deliveries.append($0) }
        var next: UInt64 = 0
        var received = 0
        for case .bytes(let start, let data) in deliveries {
            #expect(start == next)
            next += UInt64(data.count)
            received += data.count
        }
        #expect(received == 16000)
        #expect(deliveries.last == .ended(.exited))
    }
}
