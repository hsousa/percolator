import Dispatch
import Synchronization
@testable import PercolatorClient

/// Runs on a `DaemonClient`'s executor without holding the client strongly, so a test can drop the client's last
/// reference while another thread runs its actor (#1093). `unowned` keeps the client's memory (not the client) alive.
actor ExecutorSquatter {
    nonisolated let unownedExecutor: UnownedSerialExecutor
    private unowned let memory: DaemonClient
    private let holding = Atomic(false)
    private let gate = DispatchSemaphore(value: 0)

    init(on client: DaemonClient) {
        unownedExecutor = client.unownedExecutor
        memory = client
    }

    nonisolated var isHolding: Bool { holding.load(ordering: .acquiring) }

    /// Blocks the executor's thread until `release()` (bounded: a test that never releases fails on its time limit).
    func hold() {
        holding.store(true, ordering: .releasing)
        _ = gate.wait(timeout: .now() + 30)
    }

    nonisolated func release() { gate.signal() }
}
