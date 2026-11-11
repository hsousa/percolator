import Foundation
import PercolatorProtocol

/// "Restart when idle" (#494, ADR 0006): a restart or quit that first waits until no agent is busy. While it waits the
/// manager holds new work (`SessionManager.draining`), and `Snapshot.drain` (`daemon.drain`) says what it still waits for,
/// checked every `interval`. Once nothing blocks, running queues are stored to load running and the daemon stops through
/// the same path as `daemon.shutdown`. Never ends by timeout: only idle agents, a cancel, or a stop now end it.
actor DaemonDrainer {
    static let defaultInterval: Duration = .seconds(1)

    private let store: StateStore
    private let manager: SessionManager
    /// Stops the daemon (`ShutdownRequests.stop`): true when this started it, false when one already runs, nil when
    /// this daemon can't stop by request.
    private let stopDaemon: @Sendable (_ restart: Bool) async -> Bool?
    /// Whether `stopDaemon` can work at all (an embedded or test daemon without a handler refuses drains).
    private let canStop: @Sendable () -> Bool
    private let clock: any Clock<Duration>
    private let interval: Duration
    private var action: DaemonDrain.Action?
    private var loop: Task<Void, Never>?
    /// The drain found everything idle and stopped the daemon (or a stop now/shutdown took over): nothing changes any more.
    private var ended = false

    init(
        store: StateStore, manager: SessionManager, canStop: @escaping @Sendable () -> Bool,
        stopDaemon: @escaping @Sendable (_ restart: Bool) async -> Bool?,
        clock: any Clock<Duration> = ContinuousClock(), interval: Duration = DaemonDrainer.defaultInterval
    ) {
        self.store = store
        self.manager = manager
        self.canStop = canStop
        self.stopDaemon = stopDaemon
        self.clock = clock
        self.interval = interval
    }

    /// Whether a drain runs.
    var isDraining: Bool { action != nil && !ended }

    /// Starts a drain, or retargets the one running (the latest action wins). Returns the drain as published, or nil when
    /// this daemon can't stop by request or is already stopping.
    @discardableResult
    func begin(_ action: DaemonDrain.Action) async -> DaemonDrain? {
        guard !ended, canStop() else { return nil }
        let first = self.action == nil
        self.action = action
        if first { await manager.setDraining(true) }
        // Checked now, so the answer (and a mismatch's) already says what blocks; an idle daemon stops at once.
        if await check() { return await store.drain }
        if loop == nil {
            loop = Task { [weak self] in await self?.run() }
        }
        return await store.drain
    }

    /// Gives the drain up: held prompts go on. No-op without one.
    func cancel() async {
        guard action != nil, !ended else { return }
        action = nil
        loop?.cancel()
        loop = nil
        await store.setDrain(nil)
        await manager.setDraining(false)
    }

    /// The daemon stops now anyway (a stop now, a signal, `Daemon.stop`): the loop ends, and a drain under way stores its
    /// held queues to load running, as its own end would have. Returns whether one was under way.
    @discardableResult
    func takeOver() async -> Bool {
        let wasDraining = isDraining
        ended = true
        loop?.cancel()
        loop = nil
        if wasDraining { await manager.holdQueuesForRestart() }
        return wasDraining
    }

    private func run() async {
        while !Task.isCancelled {
            do { try await clock.sleep(for: interval) } catch { return }
            guard !Task.isCancelled, !ended else { return }
            if await check() { return }
        }
    }

    /// Publishes what still blocks; with nothing, stops the daemon. True once the drain ended.
    private func check() async -> Bool {
        guard let action, !ended else { return true }
        let blockers = await manager.drainBlockers()
        // A cancel or a take over while the blockers were read wins.
        guard self.action != nil, !ended else { return true }
        let drain = DaemonDrain(action: action, blockers: blockers)
        await store.setDrain(drain)
        guard drain.isIdle else { return false }
        ended = true
        loop = nil
        await manager.holdQueuesForRestart()
        // A stop already running (false) or impossible (nil) leaves the daemon to whatever runs it.
        _ = await stopDaemon(action == .restart)
        return true
    }
}
