import Foundation
import Synchronization

/// Per-connection stream bookkeeping types of `DaemonServer`.
extension DaemonServer {
    /// Set by a terminal forwarder once it has delivered `.closed` (the terminal was removed). The connection loop sweeps
    /// marked streams away on its next frame, so a long-lived connection doesn't keep entries for terminals that are gone.
    final class TerminalStreamClosed: Sendable {
        private let flag = Mutex(false)
        func mark() { flag.withLock { $0 = true } }
        var isMarked: Bool { flag.withLock { $0 } }
    }

    /// A terminal input frame bigger than a client ever sends (`DaemonClient.sendInput` cuts at `TerminalData.maxChunk`).
    struct OversizedInput: Error {}

    /// One agent's stream task on a connection (a `follow`, or an unsubscribe's stand-in) and a latch that opens once the
    /// task, and every stream it replaced, is past `conversations.subscribe`. A cold subscribe (store lookups, transcript
    /// rebuild) ignores cancellation and may take long; after it a task only sends or waits on cancellation-aware work, so
    /// only from then on can a stop timeout tell a peer that stopped reading: a replacing request waits for the latch
    /// with no timeout (cancelling the task still passes down the chain), then `settle`s the task. Connection teardown
    /// cancels these unstructured tasks but never awaits them, so the latch's unbounded wait cannot hold teardown.
    struct AgentStream: Sendable {
        let task: Task<Void, Never>
        let subscribed: Latch
    }

    /// A one-shot gate: `wait` returns once `open` has been called (at once if it already was). `wait` ignores
    /// cancellation; an `AgentStream` always opens its latch, at the latest when its task ends.
    final class Latch: Sendable {
        private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

        func open() {
            let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                guard !state.open else { return [] }
                state.open = true
                defer { state.waiters = [] }
                return state.waiters
            }
            for waiter in waiters { waiter.resume() }
        }

        func wait() async {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let isOpen = state.withLock { state in
                    if !state.open { state.waiters.append(waiter) }
                    return state.open
                }
                if isOpen { waiter.resume() }
            }
        }
    }
}
