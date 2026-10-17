import Synchronization

/// Serialises "create descriptors, mark them CLOEXEC" in `ManagedProcess` (its three pipes) and `Process.run()` in
/// `ProcessRunner`, so a concurrent spawn can't inherit a half-configured `ManagedProcess` descriptor. (`ProcessRunner`
/// creates its own `Pipe`s outside the gate; only the `run()` call is gated.) `PTYProcess` serialises its pty descriptor setup here as well.
enum SpawnGate {
    private static let lock = Mutex(())

    static func withLock<T>(_ body: () throws -> T) rethrows -> T {
        try lock.withLock { _ in try body() }
    }
}
