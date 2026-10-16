import Synchronization

/// Serialises "create descriptors, mark them CLOEXEC" against every other spawn, so a concurrent fork/exec
/// can never inherit a half-configured descriptor (ManagedProcess pipes, PTY fds, Foundation `Process` in ProcessRunner).
enum SpawnGate {
    private static let lock = Mutex(())

    static func withLock<T>(_ body: () throws -> T) rethrows -> T {
        try lock.withLock { _ in try body() }
    }
}
