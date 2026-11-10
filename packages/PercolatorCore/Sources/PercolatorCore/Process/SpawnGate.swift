import Foundation
import Synchronization

/// Serialises "create descriptors, mark them CLOEXEC" in `ManagedProcess` (its three pipes), `ProcessRunner` (its
/// `Pipe`s via `makePipe`) and `PTYProcess` (its pty), so no spawn can inherit a half-configured descriptor. Held for
/// descriptor setup only, never across a spawn: callers block a cooperative thread on it, and a spawn is slow under load
/// (#424). Every spawn path gives the child stdio plus named descriptors only (`POSIX_SPAWN_CLOEXEC_DEFAULT`, or
/// Foundation's `Process`), so spawns need no exclusion.
enum SpawnGate {
    private static let lock = Mutex(())

    static func withLock<T>(_ body: () throws -> T) rethrows -> T {
        try lock.withLock { _ in try body() }
    }

    /// A `Pipe` whose ends are CLOEXEC from before the gate opens. Foundation makes them inheritable, so a
    /// `ManagedProcess` (agent, fake claude) spawned meanwhile would keep the write end open after the command exited
    /// and its reader would never see EOF (hung `ProcessRunner.run` under load, #297). `Process` dup2s them onto the
    /// child's stdio, which clears the flag on the child's copies.
    static func makePipe() -> Pipe {
        withLock {
            let pipe = Pipe()
            for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
                _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
            }
            return pipe
        }
    }
}
