import Darwin
import Foundation
import Slots
import SlotsClient

/// The `xcodebuild` shim's test split (#1011, `TestSplit`): `build-for-testing` under pool `xcode`, then
/// `test-without-building` under pool `tests`, each its own `xcslot run` (own label, history, watchdog, timeline). The
/// destinations are isolated once, before both (#1016), so the two steps build and test on the same simulator.
struct TestSplitCommand {
    /// argv with the real tool (or `xcrun`) first.
    let command: [String]
    let environment: [String: String]
    let dispositions: SignalDispositions

    /// The run's exit status; nil = not split: queue it as it is.
    func execute() async -> Int32? {
        guard let plan = TestSplit.plan(command, environment: environment) else { return nil }
        let directory = Paths.currentDirectory
        let root = WorkspaceIdentity.detect(from: directory).worktree
        // Its failed suites once more, when asked to (#1602).
        let rerun = TestRerunCommand(environment: environment, dispositions: dispositions)
        if plan == .testsPool {
            if let status = rerun.execute(command, pool: PoolConfig.testsPool, weight: "1", label: TestRerunCommand.label(command)) { return status }
            var options = CLIParse.shimRunOptions(command: command, environment: environment, directory: directory.path, root: root)
            options.pool = PoolConfig.testsPool
            options.autoWeight = false
            options.weight = 1
            return await RunCommand(options: options, environment: environment, dispositions: dispositions, unqueuedOnRefusal: .xcodebuild)
                .execute()
        }
        guard let xcslot = ShimsCommand.runningExecutable() else { return nil }
        let rewrite = SimIsolation.rewrite(command, environment: environment)
        guard case .split(let build, let test)? = TestSplit.plan(rewrite.command, environment: environment) else { return nil }
        func run(_ step: [String], pool: String, weight: String) -> Int32 {
            let label = ShimLabel.make(command: step, directory: directory.path, root: root) ?? "xcodebuild"
            return VMTestCommand.foreground(
                [xcslot, "run", "--pool", pool, "--weight", weight, "--label", label, "--"] + step,
                environment: environment, dispositions: dispositions
            )
        }
        let built = run(build, pool: PoolConfig.xcodePool, weight: "auto:1")
        guard built == 0 else { return built }
        // The test step's inner run sees an `id=`: the clones of what the split resolved are watched here (#1361).
        let watch = SimIsolation.cloneWatch(rewrite.clones, environment: environment)
        watch?.start()
        let status = rerun.execute(test, pool: PoolConfig.testsPool, weight: "1", label: TestRerunCommand.label(test))
            ?? run(test, pool: PoolConfig.testsPool, weight: "1")
        watch?.stop()
        // A failed run, not a signal (128+n), may mean a reused simulator lost its runtime (#1030).
        if status > 0, status < 128 { SimIsolation.checkAfterFailure(rewrite.unchecked, environment: environment) }
        // The test step booted what the split slimmed (#1321): its inner run sees an `id=` and checks nothing.
        SimIsolation.checkAfterBoot(rewrite.slimmed, environment: environment)
        return status
    }
}
