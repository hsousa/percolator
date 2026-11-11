import Foundation
@testable import PercolatorCore

/// Runs a helper process to completion through the daemon's own `ProcessRunner` (#461, #469): spawn, stdin write and
/// reads never park a cooperative-pool thread, exit comes from `terminationHandler`, and cancelling the caller (the
/// test's time limit) kills the child's whole process group and throws `CancellationError` instead of waiting on it.
/// Never `Process.waitUntilExit()` in a test (`CancellableWaitGuardTests`).
enum TestProcess {
    struct Output: Sendable {
        var text: String
        var errorText: String
        var status: Int32
        var output: Data { Data(text.utf8) }
    }

    /// `input` is written to stdin, which is then closed (nil: stdin is `/dev/null`). `environment` nil inherits ours; a
    /// fixed one gets `coverage` added (the run's `CoverageEnvironment`; tests of this pass their own): the child's cwd is
    /// ours, the package dir, where an instrumented helper would otherwise write `default.profraw` (#468).
    /// `timeout` (on `clock`): the child's group is killed and `CommandTimedOut` thrown.
    static func run(
        _ executable: URL, _ arguments: [String] = [], environment: [String: String]? = nil, input: Data? = nil,
        timeout: Duration? = nil, clock: any Clock<Duration> = ContinuousClock(),
        coverage: [String: String] = CoverageEnvironment.passthrough
    ) async throws -> Output {
        let fixed = environment.map { $0.merging(coverage) { mine, _ in mine } }
        let result = try await ProcessRunner(clock: clock).run(
            executable, arguments: arguments, currentDirectory: nil, environment: fixed, timeout: timeout, input: input
        )
        return Output(text: result.stdout, errorText: result.stderr, status: result.status)
    }
}
