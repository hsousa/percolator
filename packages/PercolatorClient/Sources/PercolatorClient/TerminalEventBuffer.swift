import Foundation
import Synchronization

/// One terminal stream's unread events (#642). Output a consumer hasn't read yet merges into one event, so falling behind
/// costs bytes, not events: a stalled reader catches up with one feed instead of the stream ending. Notices keep their
/// place between outputs. Only unread output past `byteCapacity` is refused (`push` -> false): the owner then ends the
/// stream and the consumer resubscribes. One consumer (`events`); `finish` delivers what is queued, then ends.
final class TerminalEventBuffer: Sendable {
    private struct State {
        var queue: [TerminalEvent] = []
        var bytes = 0
        var finished = false
        /// The parked reader, with the id its cancellation handler matches on.
        var waiter: (id: UInt64, continuation: CheckedContinuation<TerminalEvent?, Never>)?
        var nextWaiterID: UInt64 = 0
    }

    let byteCapacity: Int
    private let state = Mutex(State())

    init(byteCapacity: Int) {
        precondition(byteCapacity > 0, "byteCapacity must be positive")
        self.byteCapacity = byteCapacity
    }

    /// The consumer's stream: each read takes the next queued event, all unread output as one.
    var events: AsyncStream<TerminalEvent> {
        AsyncStream(unfolding: { [self] in await next() })
    }

    /// Queues `event` (or hands it to a parked reader); false (nothing queued) when unread output would pass
    /// `byteCapacity` (`bounded`), or once finished. Unbounded = output already bounded elsewhere (the client's held
    /// output, released as one event, has its own caps).
    @discardableResult
    func push(_ event: TerminalEvent, bounded: Bool = true) -> Bool {
        enum Outcome { case refused, queued, handed(CheckedContinuation<TerminalEvent?, Never>) }
        let outcome: Outcome = state.withLock { state in
            guard !state.finished else { return .refused }
            if bounded, case .output(let bytes) = event, bytes.count > byteCapacity - state.bytes { return .refused }
            if let waiter = state.waiter {
                // A parked reader means nothing is queued: it takes the event as is.
                state.waiter = nil
                return .handed(waiter.continuation)
            }
            guard case .output(let bytes) = event else {
                state.queue.append(event)
                return .queued
            }
            state.bytes += bytes.count
            if case .output(var merged)? = state.queue.last {
                state.queue[state.queue.count - 1] = .output(Data())  // drop the queue's reference before appending
                merged.append(bytes)
                state.queue[state.queue.count - 1] = .output(merged)
            } else {
                state.queue.append(event)
            }
            return .queued
        }
        switch outcome {
        case .refused: return false
        case .queued: return true
        case .handed(let continuation):
            continuation.resume(returning: event)
            return true
        }
    }

    /// No more events: the queued ones are still read (unless `discardingQueued`: a stream ended for falling behind is
    /// repainted by a fresh replay, so parsing its backlog would be wasted), then the stream ends.
    func finish(discardingQueued: Bool = false) {
        let waiter: CheckedContinuation<TerminalEvent?, Never>? = state.withLock { state in
            state.finished = true
            if discardingQueued {
                state.queue.removeAll()
                state.bytes = 0
            }
            defer { state.waiter = nil }
            return state.waiter?.continuation
        }
        waiter?.resume(returning: nil)
    }

    /// A reader is suspended waiting for an event (a test seam).
    var hasParkedReader: Bool { state.withLock { $0.waiter != nil } }

    func next() async -> TerminalEvent? {
        let id: UInt64 = state.withLock { state in
            state.nextWaiterID += 1
            return state.nextWaiterID
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<TerminalEvent?, Never>) in
                let taken: TerminalEvent?? = state.withLock { state in
                    if !state.queue.isEmpty {
                        let event = state.queue.removeFirst()
                        if case .output(let bytes) = event { state.bytes -= bytes.count }
                        return .some(event)
                    }
                    if state.finished { return .some(nil) }
                    if Task.isCancelled {
                        Self.abandon(&state)
                        return .some(nil)
                    }
                    // A second concurrent reader is a misuse; the newer one wins, the older one ends.
                    let previous = state.waiter?.continuation
                    state.waiter = (id, continuation)
                    previous?.resume(returning: nil)
                    return .none
                }
                if case .some(let event) = taken { continuation.resume(returning: event) }
            }
        } onCancel: {
            let waiter: CheckedContinuation<TerminalEvent?, Never>? = state.withLock { state in
                guard let waiter = state.waiter, waiter.id == id else { return nil }
                state.waiter = nil
                Self.abandon(&state)
                return waiter.continuation
            }
            waiter?.resume(returning: nil)
        }
    }

    /// The reader was cancelled: nobody reads this stream any more. Finished, so the next output is refused and the
    /// client ends the stream and unsubscribes instead of buffering for nobody. (A reader that just stops iterating has
    /// no hook: its stream fills to `byteCapacity`, then ends the same way.)
    private static func abandon(_ state: inout State) {
        state.finished = true
        state.queue.removeAll()
        state.bytes = 0
    }
}
