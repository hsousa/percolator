import Foundation
import PercolatorProtocol

/// DEBUG-only (like `TerminalShellOverride`): UI tests run the daemon against scripted simulators. A Release daemon
/// ignores both variables. `SimctlRunning`/`SimWorking` are internal, so the executable gets the pair as an opaque
/// `SimulatorOverrides` (`current()`) and hands it to `Daemon(…, simulators:)`.
public enum SimulatorOverride {
    /// `PERCOLATOR_SIMCTL` = an executable run instead of `xcrun simctl` (its arguments are simctl's).
    static func simctl(environment: [String: String] = ProcessInfo.processInfo.environment,
                       debug: Bool = PercolatorHome.isDebugBuild) -> (any SimctlRunning)? {
        guard let url = executable(environment["PERCOLATOR_SIMCTL"], debug: debug) else { return nil }
        return ProcessSimctlRunner(executable: url, prefixArguments: [])
    }

    /// `PERCOLATOR_SIM_WORKER` = an executable used as `percolator-sim-worker`.
    static func workerFactory(environment: [String: String] = ProcessInfo.processInfo.environment,
                              debug: Bool = PercolatorHome.isDebugBuild) -> (@Sendable (String) -> any SimWorking)? {
        guard let url = executable(environment["PERCOLATOR_SIM_WORKER"], debug: debug) else { return nil }
        return { udid in SimWorkerClient(executable: url, udid: udid) }
    }

    /// Both overrides read from `environment`; each nil (production default) unless DEBUG and an executable path.
    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment,
                               debug: Bool = PercolatorHome.isDebugBuild) -> SimulatorOverrides {
        SimulatorOverrides(simctl: simctl(environment: environment, debug: debug),
                           workerFactory: workerFactory(environment: environment, debug: debug))
    }

    private static func executable(_ path: String?, debug: Bool) -> URL? {
        guard debug, let path, !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}

/// What `SimulatorOverride.current()` found; `.none` = the production `xcrun simctl` and embedded worker.
public struct SimulatorOverrides: Sendable {
    let simctl: (any SimctlRunning)?
    let workerFactory: (@Sendable (String) -> any SimWorking)?

    public static let none = SimulatorOverrides(simctl: nil, workerFactory: nil)
}
