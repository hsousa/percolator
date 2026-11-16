import Foundation
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TerminalEventBufferTests {
    static func out(_ text: String) -> TerminalEvent { .output(Data(text.utf8)) }

    @Test func unreadOutputMergesAndNoticesKeepTheirPlace() async {
        let buffer = TerminalEventBuffer(byteCapacity: 100)
        #expect(buffer.push(Self.out("a")))
        #expect(buffer.push(Self.out("b")))
        #expect(buffer.push(.ended(.inputDropped)))
        #expect(buffer.push(Self.out("c")))
        buffer.finish()
        var all: [TerminalEvent] = []
        for await event in buffer.events { all.append(event) }
        #expect(all == [Self.out("ab"), .ended(.inputDropped), Self.out("c")])
    }

    @Test func outputPastTheCapacityIsRefusedAndReadingFreesRoom() async {
        let buffer = TerminalEventBuffer(byteCapacity: 4)
        #expect(buffer.push(Self.out("abc")))
        #expect(!buffer.push(Self.out("de")))
        #expect(buffer.push(Self.out("d")))
        // Notices cost no bytes.
        #expect(buffer.push(.ended(.inputDropped)))
        #expect(await buffer.next() == Self.out("abcd"))
        #expect(buffer.push(Self.out("efgh")))
        #expect(await buffer.next() == .ended(.inputDropped))
        #expect(await buffer.next() == Self.out("efgh"))
    }

    @Test func aParkedReaderTakesThePushedEvent() async {
        let buffer = TerminalEventBuffer(byteCapacity: 10)
        let reader = Task { await buffer.next() }
        await waitForParkedReader(buffer)
        #expect(buffer.push(Self.out("live")))
        #expect(await reader.value == Self.out("live"))
    }

    @Test func finishDeliversWhatIsQueuedThenEndsAndRefusesMore() async {
        let buffer = TerminalEventBuffer(byteCapacity: 10)
        buffer.push(Self.out("x"))
        buffer.finish()
        #expect(!buffer.push(Self.out("y")))
        #expect(!buffer.push(.ended(.closed)))
        #expect(await buffer.next() == Self.out("x"))
        #expect(await buffer.next() == nil)
    }

    @Test func finishEndsAParkedReader() async {
        let buffer = TerminalEventBuffer(byteCapacity: 10)
        let reader = Task { await buffer.next() }
        await waitForParkedReader(buffer)
        buffer.finish()
        #expect(await reader.value == nil)
    }

    /// A cancelled reader is gone: the buffer finishes, so later output is refused (the client then ends the stream and
    /// unsubscribes) instead of piling up for nobody.
    @Test func cancellingAParkedReaderEndsItAndTheBuffer() async {
        let buffer = TerminalEventBuffer(byteCapacity: 10)
        let reader = Task { await buffer.next() }
        await waitForParkedReader(buffer)
        reader.cancel()
        #expect(await reader.value == nil)
        #expect(!buffer.hasParkedReader)
        #expect(!buffer.push(Self.out("later")))
        #expect(await buffer.next() == nil)
    }

    @Test func discardingFinishDropsWhatIsQueued() async {
        let buffer = TerminalEventBuffer(byteCapacity: 10)
        buffer.push(Self.out("stale"))
        buffer.finish(discardingQueued: true)
        #expect(await buffer.next() == nil)
    }

    @Test func anUnboundedPushIgnoresTheCapacity() async {
        let buffer = TerminalEventBuffer(byteCapacity: 2)
        #expect(buffer.push(Self.out("held replay"), bounded: false))
        #expect(!buffer.push(Self.out("x")))
        #expect(await buffer.next() == Self.out("held replay"))
    }

    @Test func aReaderCancelledBeforeItParksReturnsNil() async {
        let buffer = TerminalEventBuffer(byteCapacity: 10)
        let reader = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await buffer.next()
        }
        #expect(await reader.value == nil)
        #expect(!buffer.hasParkedReader)
        #expect(!buffer.push(Self.out("later")))
    }

    @Test func aSecondReaderEndsTheFirst() async {
        let buffer = TerminalEventBuffer(byteCapacity: 10)
        let first = Task { await buffer.next() }
        await waitForParkedReader(buffer)
        let second = Task { await buffer.next() }
        #expect(await first.value == nil)
        await waitForParkedReader(buffer)
        buffer.push(Self.out("z"))
        #expect(await second.value == Self.out("z"))
    }

    /// Suspends (yielding the pool) until a reader is parked; cancellable through the suite's time limit.
    private func waitForParkedReader(_ buffer: TerminalEventBuffer) async {
        while !buffer.hasParkedReader, !Task.isCancelled { await Task.yield() }
    }
}
