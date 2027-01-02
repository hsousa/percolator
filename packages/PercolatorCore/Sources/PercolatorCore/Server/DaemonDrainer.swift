import Foundation
import PercolatorProtocol

/// "Restart when idle" (#494, ADR 0006): a restart or quit that first waits until no agent is busy. A holding drain makes
/// the manager hold new work (`SessionManager.draining`) so it converges; a non-holding one (#1248, ADR 0040) lets work
/// run and stops the first time nothing blocks: it holds, checks again, and releases the hold if something started
/// meanwhile. `Snapshot.drain` (`daemon.drain`) says what it still waits for, checked every `interval`. Once nothing
/// blocks, running queues are stored to load running and the daemon stops through the same path as `daemon.shutdown`.
/// Never ends by timeout: only idle agents, a cancel, or a stop now end it.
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
    /// Tests: runs once a non-holding drain holds for its final check, before it reads the blockers again.
    private let beforeFinalCheck: (@Sendable () async -> Void)?
    private var action: DaemonDrain.Action?
    /// Whether the person asked to hold new work until the restart.
    private var holds = true
    /// A non-holding drain found nothing busy and holds while it checks again.
    private var finalHold = false
    private var loop: Task<Void, Never>?
    /// The newest check: the next one waits for it (`check`).
    private var lastCheck: Task<Bool, Never>?
    /// The drain found everything idle and stopped the daemon (or a stop now/shutdown took over): nothing changes any more.
    private var ended = false

    init(
        store: StateStore, manager: SessionManager, canStop: @escaping @Sendable () -> Bool,
        stopDaemon: @escaping @Sendable (_ restart: Bool) async -> Bool?,
        clock: any Clock<Duration> = ContinuousClock(), interval: Duration = DaemonDrainer.defaultInterval,
        beforeFinalCheck: (@Sendable () async -> Void)? = nil
    ) {
        self.store = store
        self.manager = manager
        self.canStop = canStop
        self.stopDaemon = stopDaemon
        self.clock = clock
        self.interval = interval
        self.beforeFinalCheck = beforeFinalCheck
    }

    /// Whether a drain runs.
    var isDraining: Bool { action != nil && !ended }

    /// Starts a drain, or retargets the one running (the latest action and hold win). Returns the drain as published, or
    /// nil when this daemon can't stop by request or is already stopping.
    @discardableResult
    func begin(_ action: DaemonDrain.Action, holds: Bool = true) async -> DaemonDrain? {
        guard !ended, canStop() else { return nil }
        self.action = action
        self.holds = holds
        await applyHold()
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
        finalHold = false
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
        if wasDraining {
            // A non-holding drain let work run: nothing new starts in the stop's last moments either.
            await manager.setDraining(true)
            await manager.holdQueuesForRestart()
        }
        return wasDraining
    }

    /// The manager holds new work while the person asked for it or the final check runs.
    private func applyHold() async {
        await manager.setDraining(action != nil && (holds || finalHold))
    }

    private func run() async {
        while !Task.isCancelled {
            do { try await clock.sleep(for: interval) } catch { return }
            guard !Task.isCancelled, !ended else { return }
            if await check() { return }
        }
    }

    /// One check at a time (the loop's and a retarget's `begin` would share the final hold): each waits for the one
    /// before it. True once the drain ended.
    private func check() async -> Bool {
        let previous = lastCheck
        let next = Task { _ = await previous?.value; return await self.checkNow() }
        lastCheck = next
        return await next.value
    }

    /// Publishes what still blocks; with nothing, stops the daemon. A non-holding drain publishes an idle reading only
    /// once its final check confirmed it (idle reads "about to stop" to clients). True once the drain ended.
    private func checkNow() async -> Bool {
        guard action != nil, !ended else { return true }
        guard var drain = await readDrain() else { return true }
        if holds || !drain.isIdle {
            guard await publish(drain) else { return true }
            guard drain.isIdle else { return false }
        } else {
            // Work may start until the manager holds it: hold, then look again.
            finalHold = true
            await applyHold()
            await beforeFinalCheck?()
            guard let again = await readDrain() else { return true }
            finalHold = false
            guard await publish(again) else { return true }
            guard again.isIdle else {
                await applyHold()
                return false
            }
            drain = again
        }
        guard !ended else { return true }
        ended = true
        loop = nil
        await manager.holdQueuesForRestart()
        // A stop already running (false) or impossible (nil) leaves the daemon to whatever runs it.
        _ = await stopDaemon(drain.action == .restart)
        return true
    }

    /// What blocks now; nil when a cancel or a take over came meanwhile (it wins).
    private func readDrain() async -> DaemonDrain? {
        // A release (non-holding retarget, or a final check that found work) sends held queues on in the background.
        await manager.heldQueuesResumed()
        let blockers = await manager.drainBlockers()
        let clones = await store.projectClones.count(where: \.isRunning)
        guard let action, !ended else { return nil }
        return DaemonDrain(action: action, blockers: blockers, holdsNewWork: holds, clones: clones)
    }

    /// Publishes `drain` unless a cancel or a take over came meanwhile (false).
    private func publish(_ drain: DaemonDrain) async -> Bool {
        guard action != nil, !ended else { return false }
        await store.setDrain(drain)
        return true
    }
}
