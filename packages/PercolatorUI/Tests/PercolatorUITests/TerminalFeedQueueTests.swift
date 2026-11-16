import Foundation
import Synchronization
import Testing
@testable import PercolatorUI

/// The off-main feed of a terminal renderer (#642): order, merging behind a running batch, room, drain.
@Suite(.timeLimit(.minutes(1))) struct TerminalFeedQueueTests {
    /// Records each op the worker runs; while `held`, the worker blocks inside its first op until `release()`.
    final class Recorder: Sendable {
        private let log = Mutex<[String]>([])
        private let gate = DispatchSemaphore(value: 0)
        private let holding: Mutex<Bool>
        let entered = DispatchSemaphore(value: 0)

        init(held: Bool) { holding = Mutex(held) }

        var ops: [String] { log.withLock { $0 } }

        func release() { gate.signal() }

        func perform(_ op: TerminalFeedQueue.Item) {
            let hold = holding.withLock { held in
                defer { held = false }
                return held
            }
            if hold {
                entered.signal()
                // A worker thread, never the cooperative pool; bounded so a failed test can't wedge it.
                _ = gate.wait(timeout: .now() + 30)
            }
            log.withLock { log in
                switch op {
                case .reset: log.append("<reset>")
                case .bytes(let data, let replay): log.append((replay ? "replay:" : "live:") + String(decoding: data, as: UTF8.self))
                }
            }
        }
    }

    static func bytes(_ text: String, replay: Bool = false) -> TerminalFeedQueue.Item { .bytes(Data(text.utf8), replay: replay) }

    /// Waits on a worker semaphore from a plain thread (never the cooperative pool).
    static func entered(_ recorder: Recorder) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Thread.detachNewThread {
                _ = recorder.entered.wait(timeout: .now() + 30)
                continuation.resume()
            }
        }
    }

    @Test func opsRunInOrderAndBytesBehindARunningBatchMergeByKind() async {
        let recorder = Recorder(held: true)
        let queue = TerminalFeedQueue { recorder.perform($0) }
        queue.enqueue(Self.bytes("first"))
        await Self.entered(recorder)
        queue.enqueue(.reset)
        queue.enqueue(Self.bytes("a", replay: true))
        queue.enqueue(Self.bytes("b", replay: true))
        queue.enqueue(Self.bytes("c"))
        queue.enqueue(Self.bytes("d"))
        queue.enqueue(.reset)
        queue.enqueue(Self.bytes("e"))
        recorder.release()
        await queue.drained()
        #expect(recorder.ops == ["live:first", "<reset>", "replay:ab", "live:cd", "<reset>", "live:e"])
        #expect(queue.pendingBytes == 0)
    }

    @Test func waitForRoomSuspendsPastTheRoomUntilTheWorkerCatchesUp() async {
        let recorder = Recorder(held: true)
        let queue = TerminalFeedQueue(room: 4) { recorder.perform($0) }
        queue.enqueue(Self.bytes("12345678"))
        await Self.entered(recorder)
        #expect(queue.pendingBytes == 8)
        let waiter = Task { await queue.waitForRoom() }
        recorder.release()
        await waiter.value
        #expect(queue.pendingBytes <= 4)
    }

    @Test func waitForRoomReturnsAtOnceWithRoom() async {
        let queue = TerminalFeedQueue(room: 100) { _ in }
        queue.enqueue(Self.bytes("small"))
        await queue.waitForRoom()
        await queue.drained()
        #expect(queue.pendingBytes == 0)
    }

    @Test func cancellingAWaitEndsIt() async {
        let recorder = Recorder(held: true)
        let queue = TerminalFeedQueue(room: 1) { recorder.perform($0) }
        queue.enqueue(Self.bytes("too much"))
        await Self.entered(recorder)
        let room = Task { await queue.waitForRoom() }
        let drained = Task { await queue.drained() }
        room.cancel()
        drained.cancel()
        await room.value
        await drained.value
        #expect(queue.pendingBytes == 8)
        recorder.release()
        await queue.drained()
        #expect(recorder.ops == ["live:too much"])
    }

    @Test func drainedReturnsAtOnceWhenIdleAndTheQueueRestartsAfterIdling() async {
        let recorder = Recorder(held: false)
        let queue = TerminalFeedQueue { recorder.perform($0) }
        await queue.drained()
        queue.enqueue(Self.bytes("one"))
        await queue.drained()
        queue.enqueue(Self.bytes("two"))
        await queue.drained()
        #expect(recorder.ops == ["live:one", "live:two"])
    }
}
