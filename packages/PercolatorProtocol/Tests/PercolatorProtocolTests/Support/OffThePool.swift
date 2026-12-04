import Dispatch
import Testing

/// Runs jobs on GCD threads at default QoS (the cooperative pool's: a lower one starved the scans past their limits on
/// a loaded runner): a task preferring it runs its synchronous code there, off Swift's cooperative pool (one thread per
/// core: 3 on the CI runner).
final class ScanExecutor: TaskExecutor {
    static let label = "dev.percolator.tests.scan"
    static let shared = ScanExecutor()

    private let queue = DispatchQueue(label: ScanExecutor.label, qos: .default, attributes: .concurrent)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.async { job.runSynchronously(on: executor) }
    }
}

/// `.offThePool`: the suite's tests run on `ScanExecutor` (#1234). For CPU-bound repo scans (the guards): run on the
/// cooperative pool, a few at once held all 3 of the CI runner's threads for up to 80 s, and every async test beside
/// them stalled into its deadline or time limit. Task-locals (the running test, its issues) are kept.
struct OffThePoolTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await withTaskExecutorPreference(ScanExecutor.shared) { try await function() }
    }
}

extension Trait where Self == OffThePoolTrait {
    static var offThePool: Self { Self() }
}
