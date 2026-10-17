import Foundation
import Synchronization

/// Runs the daemon's shutdown on the first termination signal and bounds it. Deliberately not built on a task
/// group: a group awaits every child, so a `stop` that ignores cancellation would keep the bound from ever firing.
/// The watchdog is a plain dispatch timer that calls `exit` independently of the stop task.
public final class ShutdownCoordinator: Sendable {
    private let begun = Mutex(false)
    private let stop: @Sendable () async -> Void
    private let timeout: TimeInterval
    private let exit: @Sendable (Int32) -> Void
    private let killGroups: @Sendable () -> Void

    /// - Parameters:
    ///   - exit: Called with 0 once `stop` returns, 1 on timeout or a repeated signal.
    public convenience init(timeout: TimeInterval = 10, stop: @escaping @Sendable () async -> Void, exit: @escaping @Sendable (Int32) -> Void) {
        self.init(timeout: timeout, killGroups: { ProcessGroupRegistry.shared.killAll() }, stop: stop, exit: exit)
    }

    /// - Parameters:
    ///   - killGroups: Called just before a forced `exit(1)` (timeout or repeated signal); in production it
    ///     SIGKILLs every live agent and terminal process group, so none outlives the daemon.
    public init(
        timeout: TimeInterval,
        killGroups: @escaping @Sendable () -> Void,
        stop: @escaping @Sendable () async -> Void,
        exit: @escaping @Sendable (Int32) -> Void
    ) {
        self.killGroups = killGroups
        self.timeout = timeout
        self.stop = stop
        self.exit = exit
    }

    /// Call for every termination signal. The first starts the shutdown; later ones force-exit with 1.
    public func signalReceived() {
        let first = begun.withLock { begun in
            defer { begun = true }
            return !begun
        }
        let exit = self.exit
        let killGroups = self.killGroups
        guard first else {
            killGroups()
            return exit(1)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            killGroups()
            exit(1)
        }
        let stop = self.stop
        Task {
            await stop()
            exit(0)
        }
    }
}
