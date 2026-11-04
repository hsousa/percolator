import Foundation
import PercolatorProtocol
import Synchronization

/// Terminal input waiting for `DaemonClient`'s sender task, bounded by frame count and by input bytes (headers
/// excluded). A frame the sender has taken (`next()`) no longer counts. Not actor state: the sender parks here holding
/// only the queue, never the client, so a client dropped without `close()` still deinits (and `close()`s the queue).
final class TerminalInputQueue: Sendable {
    private struct State {
        var frames: [Frame] = []
        var head = 0
        var bytes = 0
        var waiter: CheckedContinuation<Frame?, Never>?
        var closed = false

        var count: Int { frames.count - head }

        mutating func pop() -> Frame {
            let frame = frames[head]
            head += 1
            bytes -= frame.payload.count - TerminalData.headerLength
            if head == frames.count {
                frames.removeAll(keepingCapacity: true)
                head = 0
            } else if head >= 64, head * 2 >= frames.count {
                frames.removeFirst(head)
                head = 0
            }
            return frame
        }
    }

    private let state = Mutex(State())
    private let frameCapacity: Int
    private let byteCapacity: Int

    init(frameCapacity: Int, byteCapacity: Int) {
        self.frameCapacity = frameCapacity
        self.byteCapacity = byteCapacity
    }

    /// Frames and input bytes still queued, and whether `next()` is parked (test visibility).
    var pending: (frames: Int, bytes: Int, parked: Bool) {
        state.withLock { ($0.count, $0.bytes, $0.waiter != nil) }
    }

    /// All-or-nothing: false (nothing queued) when the queue can't take every frame or all `bytes`, or is closed.
    func enqueue(_ frames: [Frame], bytes: Int) -> Bool {
        var handOff: (CheckedContinuation<Frame?, Never>, Frame)?
        let accepted: Bool = state.withLock { s in
            guard !s.closed, s.count + frames.count <= frameCapacity, s.bytes + bytes <= byteCapacity else { return false }
            for frame in frames {
                s.frames.append(frame)
                s.bytes += frame.payload.count - TerminalData.headerLength
            }
            if let waiter = s.waiter {
                s.waiter = nil
                handOff = (waiter, s.pop())
            }
            return true
        }
        if let (waiter, frame) = handOff { waiter.resume(returning: frame) }
        return accepted
    }

    /// The next frame in order, suspending while the queue is empty; nil once closed. One caller (the sender) at a time.
    func next() async -> Frame? {
        await withCheckedContinuation { continuation in
            enum Outcome { case frame(Frame), end, parked }
            let outcome: Outcome = state.withLock { s in
                if s.count > 0 { return .frame(s.pop()) }
                if s.closed { return .end }
                s.waiter = continuation
                return .parked
            }
            switch outcome {
            case .frame(let frame): continuation.resume(returning: frame)
            case .end: continuation.resume(returning: nil)
            case .parked: break
            }
        }
    }

    /// Drops everything queued and ends the sender (a parked `next()` returns nil). Idempotent.
    func close() {
        let waiter: CheckedContinuation<Frame?, Never>? = state.withLock { s in
            s.closed = true
            s.frames.removeAll()
            s.head = 0
            s.bytes = 0
            defer { s.waiter = nil }
            return s.waiter
        }
        waiter?.resume(returning: nil)
    }
}
