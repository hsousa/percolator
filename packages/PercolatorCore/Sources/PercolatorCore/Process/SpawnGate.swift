import Foundation
import Synchronization

/// Serialises "create descriptors, mark them CLOEXEC" in `ManagedProcess` (its three pipes), `ProcessRunner` (its
/// `Pipe`s via `makePipe`) and `PTYProcess` (its pty), so no spawn can inherit a half-configured descriptor. Held for
/// descriptor setup only, never across a spawn: callers block a cooperative thread on it, and a spawn is slow under load
/// (#424). Every spawn path gives the child stdio plus named descriptors only (`POSIX_SPAWN_CLOEXEC_DEFAULT`, or
/// Foundation's `Process`), so spawns need no exclusion.
final class SpawnGate: Sendable {
    /// The one gate production uses.
    static let shared = SpawnGate()

    /// The gate the static entry points use: `shared`, unless a test binds a private one with `$current.withValue`, so a
    /// test holding a gate on purpose never stops every other test's spawns (#461). A caller that hops to another thread
    /// reads it first (task-locals don't follow a `Thread`).
    @TaskLocal static var current: SpawnGate = shared

    private let lock = Mutex(())
    /// Test seam: called on a caller's thread when it finds the gate held, right before it blocks.
    private let onWait: (@Sendable () -> Void)?

    init(onWait: (@Sendable () -> Void)? = nil) {
        self.onWait = onWait
    }

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        if let onWait {
            if let result = try lock.withLockIfAvailable({ _ in try body() }) { return result }
            onWait()
        }
        return try lock.withLock { _ in try body() }
    }

    static func withLock<T>(_ body: () throws -> T) rethrows -> T {
        try current.withLock(body)
    }

    /// A `Pipe` whose ends are CLOEXEC from before the gate opens. Foundation makes them inheritable, so a
    /// `ManagedProcess` (agent, fake claude) spawned meanwhile would keep the write end open after the command exited
    /// and its reader would never see EOF (hung `ProcessRunner.run` under load, #297). `Process` dup2s them onto the
    /// child's stdio, which clears the flag on the child's copies.
    func makePipe() -> Pipe {
        withLock {
            let pipe = Pipe()
            for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
                _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
            }
            return pipe
        }
    }

    static func makePipe() -> Pipe {
        current.makePipe()
    }
}
