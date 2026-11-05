import Foundation
import Synchronization

/// Serialises "create descriptors, mark them CLOEXEC" in `ManagedProcess` (its three pipes) and `ProcessRunner` (its
/// `Pipe`s via `makePipe`, and `Process.run()`), so a concurrent spawn can't inherit a half-configured descriptor.
/// `PTYProcess` serialises its pty descriptor setup here as well.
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
