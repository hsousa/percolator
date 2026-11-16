import Foundation

/// Runs blocking filesystem work on the I/O queue (`BlockingIO`) and stops waiting after `seconds`, or at once when the
/// caller is cancelled (`CancellationError`, #599). A stalled volume can block a syscall indefinitely: the work keeps its
/// thread until the call returns, but the answer doesn't wait for it. Each retry against a hung volume parks another GCD
/// thread (no cap); a caller that retries often (#226) should coalesce.
enum Deadline {
    /// `clock` times `seconds` (tests drive it).
    static func run<T: Sendable>(
        seconds: Double, timeoutMessage: String, clock: any Clock<Duration> = ContinuousClock(), _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await BlockingIO.run(timeout: (seconds, timeoutMessage, clock), work)
    }
}
