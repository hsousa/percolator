import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TerminalInputQueueTests {
    /// A frame carrying `size` input bytes (`size` is the whole of its accounting: headers are excluded).
    private static func frame(_ size: Int, tag: UInt8 = 0) -> Frame {
        Frame(kind: .data, payload: Data(repeating: tag, count: TerminalData.headerLength + size))
    }

    private static func tag(_ frame: Frame?) -> UInt8? {
        frame?.payload.last
    }

    /// Starts `next()` in a task and waits until it is parked in the queue.
    private static func park(_ queue: TerminalInputQueue) async -> Task<Frame?, Never> {
        let task = Task { await queue.next() }
        _ = await pollUntil { queue.pending.parked }
        return task
    }

    @Test func framesComeOutInOrder() async {
        let queue = TerminalInputQueue(frameCapacity: 8, byteCapacity: 100)
        #expect(queue.enqueue([Self.frame(1, tag: 1), Self.frame(1, tag: 2)], bytes: 2))
        #expect(queue.enqueue([Self.frame(1, tag: 3)], bytes: 1))
        #expect(Self.tag(await queue.next()) == 1)
        #expect(Self.tag(await queue.next()) == 2)
        #expect(Self.tag(await queue.next()) == 3)
        #expect(queue.pending.frames == 0)
    }

    @Test func anEnqueueOverTheFrameCapacityAppendsNothing() {
        let queue = TerminalInputQueue(frameCapacity: 3, byteCapacity: 100)
        #expect(queue.enqueue([Self.frame(1)], bytes: 1))
        #expect(!queue.enqueue([Self.frame(1), Self.frame(1), Self.frame(1)], bytes: 3))
        #expect(queue.pending.frames == 1)
        #expect(queue.pending.bytes == 1)
        // The refused batch left the room it found.
        #expect(queue.enqueue([Self.frame(1), Self.frame(1)], bytes: 2))
        #expect(queue.pending.frames == 3)
    }

    @Test func anEnqueueOverTheByteCapacityAppendsNothing() {
        let queue = TerminalInputQueue(frameCapacity: 10, byteCapacity: 10)
        #expect(queue.enqueue([Self.frame(6)], bytes: 6))
        #expect(!queue.enqueue([Self.frame(2), Self.frame(3)], bytes: 5))
        #expect(queue.pending.frames == 1)
        #expect(queue.pending.bytes == 6)
        #expect(queue.enqueue([Self.frame(4)], bytes: 4))
        #expect(queue.pending.bytes == 10)
    }

    @Test func popReleasesItsBytes() async {
        let queue = TerminalInputQueue(frameCapacity: 10, byteCapacity: 10)
        #expect(queue.enqueue([Self.frame(5, tag: 1), Self.frame(5, tag: 2)], bytes: 10))
        #expect(!queue.enqueue([Self.frame(1)], bytes: 1))
        #expect(Self.tag(await queue.next()) == 1)
        #expect(queue.pending.bytes == 5)
        #expect(queue.enqueue([Self.frame(5)], bytes: 5))
        #expect(queue.pending.bytes == 10)
    }

    @Test func aParkedNextTakesTheFrameAndTheHandOffReleasesItsBytes() async {
        let queue = TerminalInputQueue(frameCapacity: 10, byteCapacity: 10)
        let taker = await Self.park(queue)
        #expect(queue.enqueue([Self.frame(4, tag: 7), Self.frame(3, tag: 8)], bytes: 7))
        #expect(Self.tag(await taker.value) == 7)
        let pending = queue.pending
        #expect(!pending.parked)
        #expect(pending.frames == 1)
        #expect(pending.bytes == 3)
        #expect(Self.tag(await queue.next()) == 8)
        #expect(queue.pending.bytes == 0)
    }

    @Test func closeEndsAParkedNext() async {
        let queue = TerminalInputQueue(frameCapacity: 10, byteCapacity: 10)
        let taker = await Self.park(queue)
        queue.close()
        #expect(await taker.value == nil)
        #expect(!queue.pending.parked)
    }

    @Test func closeRefusesFurtherInputEndsNextAndDropsWhatWasQueued() async {
        let queue = TerminalInputQueue(frameCapacity: 10, byteCapacity: 10)
        #expect(queue.enqueue([Self.frame(2), Self.frame(2)], bytes: 4))
        queue.close()
        queue.close()
        #expect(queue.pending.frames == 0)
        #expect(queue.pending.bytes == 0)
        #expect(!queue.enqueue([Self.frame(1)], bytes: 1))
        #expect(await queue.next() == nil)
    }
}
