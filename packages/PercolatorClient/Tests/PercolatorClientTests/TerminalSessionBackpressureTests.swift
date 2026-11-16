import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A renderer that parses off main and falls behind holds the session's loop (#642): nothing more is read until it has
/// room, so the backlog waits merged in the client's stream buffer.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalSessionBackpressureTests {
    /// Records like `RecordingSink`; its first `waitForRoom` suspends until `open()`.
    final class GatedSink: TerminalOutputSink {
        private(set) var log: [String] = []
        private(set) var isWaiting = false
        private var gate: CheckedContinuation<Void, Never>?
        private var opened = false

        func reset() { log.append("<reset>") }
        func feed(_ bytes: Data) { log.append(String(decoding: bytes, as: UTF8.self)) }

        func waitForRoom() async {
            guard !opened else { return }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    gate = continuation
                    isWaiting = true
                }
            } onCancel: {
                Task { @MainActor in self.open() }
            }
        }

        func open() {
            opened = true
            isWaiting = false
            gate?.resume()
            gate = nil
        }
    }

    private func settle(_ condition: @MainActor () -> Bool) async {
        await settleTerminal(condition)
    }

    @Test func aRendererWithoutRoomHoldsTheNextReadUntilItHasRoom() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = TerminalSession(terminal: FakeTerminalSource.terminal, source: { source })
        let sink = GatedSink()
        session.bind(sink)
        session.start()
        continuation.yield(.output(Data("a".utf8)))
        continuation.yield(.output(Data("b".utf8)))
        await settle { sink.isWaiting }
        // The loop is parked in `waitForRoom` after "a": "b" is still unread.
        #expect(sink.log == ["<reset>", "a"])
        sink.open()
        await settle { sink.log.count == 3 }
        #expect(sink.log == ["<reset>", "a", "b"])
        #expect(source.attaches == 1)
        continuation.finish()
        await session.stop()
    }

    /// Events reach the renderer whole unless they straddle the replay's end; an empty one paints nothing.
    @Test func anEmptyOutputEventPaintsNothing() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.replay(3, events))
        let session = TerminalSession(terminal: FakeTerminalSource.terminal, source: { source })
        let sink = RecordingSink()
        session.bind(sink)
        session.start()
        continuation.yield(.output(Data()))
        continuation.yield(.output(Data("old".utf8)))
        continuation.yield(.output(Data()))
        continuation.yield(.output(Data("new".utf8)))
        await settle { sink.kinds.count == 2 }
        #expect(sink.kinds == ["replay:old", "live:new"])
        continuation.finish()
        await session.stop()
    }

    @Test func stopEndsALoopParkedOnARendererWithoutRoom() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = TerminalSession(terminal: FakeTerminalSource.terminal, source: { source })
        let sink = GatedSink()
        session.bind(sink)
        session.start()
        continuation.yield(.output(Data("a".utf8)))
        continuation.yield(.output(Data("b".utf8)))
        await settle { sink.isWaiting }
        await session.stop()
        // Cancelled while parked: the rest is never painted.
        #expect(sink.log == ["<reset>", "a"])
        #expect(source.detaches == 1)
        continuation.finish()
    }
}
