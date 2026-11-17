import Foundation
import Synchronization

/// Runs the daemon's shutdown on the first termination signal (or `daemon.shutdown` request) and bounds it. Deliberately not built on a task
/// group: a group awaits every child, so a `stop` that ignores cancellation would keep the bound from ever firing.
/// The watchdog is a plain dispatch timer that calls `exit` independently of the stop task.
public final class ShutdownCoordinator: Sendable {
    private let begun = Mutex(false)
    /// The exit code of a claimed request whose stop `releaseRequested()` has not started yet.
    private let pendingRequest = Mutex<Int32?>(nil)
    private let stop: @Sendable () async -> Void
    private let timeout: TimeInterval
    private let exit: @Sendable (Int32) -> Void
    private let killGroups: @Sendable () -> Void
    private let requestGrace: Duration
    private let clock: any Clock<Duration>

    /// A requested shutdown's exit code for a restart: launchd's `KeepAlive {SuccessfulExit: false}` starts it again, but
    /// not while the gui domain is in on-demand-only mode, so the daemon's exit hook (`LaunchdSelfRestart`) kickstarts the job first (#238).
    public static let restartExitCode = Int32(EX_TEMPFAIL)
    /// How long a requested shutdown waits before stopping, so the request's answer and the `daemon.stopping` notice
    /// reach the local connections before they close.
    public static let defaultRequestGrace: Duration = .milliseconds(300)
    /// The bound on `stop` before a forced exit(1); percolatord's value.
    public static let defaultTimeout: TimeInterval = 10

    /// - Parameters:
    ///   - killGroups: Called just before a forced `exit(1)` (timeout or repeated signal); in production it
    ///     SIGKILLs every live agent and terminal process group, so none outlives the daemon.
    ///   - requestGrace: How long a requested shutdown waits before calling `stop`, on `clock`.
    ///   - exit: Called with 0 once `stop` returns after a signal or a requested quit, 75 (`restartExitCode`) once it
    ///     returns after a requested restart, 1 on a signal's timeout or a repeated signal; a requested shutdown's
    ///     timeout exits with its requested code.
    public init(
        timeout: TimeInterval,
        killGroups: @escaping @Sendable () -> Void,
        requestGrace: Duration = ShutdownCoordinator.defaultRequestGrace,
        clock: any Clock<Duration> = ContinuousClock(),
        stop: @escaping @Sendable () async -> Void,
        exit: @escaping @Sendable (Int32) -> Void
    ) {
        self.killGroups = killGroups
        self.requestGrace = requestGrace
        self.clock = clock
        self.timeout = timeout
        self.stop = stop
        self.exit = exit
    }

    /// Claims the shutdown; false when one (signalled or requested) already began.
    private func claim() -> Bool {
        begun.withLock { begun in
            defer { begun = true }
            return !begun
        }
    }

    /// `daemon.shutdown`, step one: claims the shutdown (atomically, so only the winning request announces it) without
    /// stopping anything. The caller publishes the `daemon.stopping` notice and then calls `releaseRequested()`, which
    /// starts the stop, so the grace runs from after the notice and never before the answer can be written. False, and
    /// nothing changes, when a shutdown is already under way; a signal afterwards force-exits 1 (`signalReceived`).
    @discardableResult
    public func requested(restart: Bool) -> Bool {
        guard claim() else { return false }
        pendingRequest.withLock { $0 = restart ? Self.restartExitCode : 0 }
        return true
    }

    /// Step two of a requested shutdown (no-op without a claimed request, or when already released): after
    /// `requestGrace`, the same bounded stop as a signal, exiting 0 for a quit (launchd leaves the job stopped) or
    /// `restartExitCode` for a restart. The watchdog exits with the same code, so a quit that hangs isn't respawned.
    /// The claimant must always call it (the request handler does, in a `defer`), or the stop never starts.
    public func releaseRequested() {
        guard let code = pendingRequest.withLock({ pending -> Int32? in
            defer { pending = nil }
            return pending
        }) else { return }
        let exit = self.exit, killGroups = self.killGroups, stop = self.stop, timeout = self.timeout, grace = requestGrace, clock = self.clock
        Task {
            try? await clock.sleep(for: grace)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                killGroups()
                exit(code)
            }
            await stop()
            exit(code)
        }
    }

    /// Whether a failed `Daemon.start` is the executable's to report with `exit(1)`: false for the `DaemonError.stopped`
    /// (or, from `DaemonServer.start`, `CancellationError`) a start throws once this shutdown began (a signal or request
    /// landing mid-start), whose stop exits with its own code.
    public func isFatalStartFailure(_ error: any Error) -> Bool {
        let shutdownError = error is CancellationError || error as? DaemonError == .stopped
        return !(shutdownError && begun.withLock { $0 })
    }

    /// Call for every termination signal. The first shutdown (signalled or requested) starts it; any later signal
    /// force-exits with 1.
    public func signalReceived() {
        let first = claim()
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
