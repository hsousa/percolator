import Foundation
import PercolatorProtocol

/// The `nonce` envelope (93, #515, ADR 0007): a local daemon's first frame, which a person client hands to the XPC
/// rendezvous so the ticket it gets redeems only on this connection. The first one counts; later ones are ignored.
struct NonceState {
    var nonce: String?
    var waiters: [UInt64: CheckedContinuation<String?, Never>] = [:]
    var nextWaiterID: UInt64 = 0
    /// The client ended: nothing more arrives.
    var ended = false
}

extension DaemonClient {
    func receiveNonce(_ nonce: String) {
        guard nonceState.nonce == nil, !nonceState.ended else { return }
        nonceState.nonce = nonce
        let waiters = nonceState.waiters.values
        nonceState.waiters.removeAll()
        for waiter in waiters { waiter.resume(returning: nonce) }
    }

    /// Synchronous, spawns nothing: safe in `deinit` (`finishStreams`).
    func finishNonceWaiters() {
        nonceState.ended = true
        let waiters = nonceState.waiters.values
        nonceState.waiters.removeAll()
        for waiter in waiters { waiter.resume(returning: nil) }
    }

    /// The connection's nonce once it arrived; nil when the client ends first or the caller is cancelled.
    public func connectionNonce() async -> String? {
        if let nonce = nonceState.nonce { return nonce }
        guard !nonceState.ended else { return nil }
        let id = nonceState.nextWaiterID
        nonceState.nextWaiterID += 1
        // No suspension between the checks above and the registration below (actor-isolated throughout).
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                } else {
                    nonceState.waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelNonceWait(id) }
        }
    }

    /// Waiting `connectionNonce()` calls, for tests.
    var nonceWaiterCount: Int { nonceState.waiters.count }

    private func cancelNonceWait(_ id: UInt64) {
        nonceState.waiters.removeValue(forKey: id)?.resume(returning: nil)
    }

    /// `connectionNonce()`, or nil once `limit` passed on `clock` (a daemon that sends none: older, or no person support).
    public func connectionNonce(within limit: Duration, clock: any Clock<Duration>) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { await self.connectionNonce() }
            group.addTask {
                try? await clock.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
