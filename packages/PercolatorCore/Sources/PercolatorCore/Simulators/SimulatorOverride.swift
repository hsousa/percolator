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

    /// Every override read from `environment`; each nil (production default) unless DEBUG and an executable path
    /// (`PERCOLATOR_SIMCTL`, `PERCOLATOR_SIM_WORKER`) or a directory (`PERCOLATOR_DEVICE_CHROME_ROOT` = DeviceKit
    /// `Chrome` dir, `PERCOLATOR_DEVICE_TYPES_ROOT` = CoreSimulator `DeviceTypes` dir; #351 frame fixtures).
    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment,
                               debug: Bool = PercolatorHome.isDebugBuild) -> SimulatorOverrides {
        SimulatorOverrides(simctl: simctl(environment: environment, debug: debug),
                           workerFactory: workerFactory(environment: environment, debug: debug),
                           chromeRoot: directory(environment["PERCOLATOR_DEVICE_CHROME_ROOT"], debug: debug),
                           deviceTypesRoot: directory(environment["PERCOLATOR_DEVICE_TYPES_ROOT"], debug: debug))
    }

    private static func executable(_ path: String?, debug: Bool) -> URL? {
        guard debug, let path, !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    private static func directory(_ path: String?, debug: Bool) -> URL? {
        var isDirectory: ObjCBool = false
        guard debug, let path, !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

/// What `SimulatorOverride.current()` found; `.none` = the production `xcrun simctl`, embedded worker and Xcode's
/// device chrome / device type dirs.
public struct SimulatorOverrides: Sendable {
    let simctl: (any SimctlRunning)?
    let workerFactory: (@Sendable (String) -> any SimWorking)?
    var chromeRoot: URL?
    var deviceTypesRoot: URL?

    public static let none = SimulatorOverrides(simctl: nil, workerFactory: nil)

    /// Frames from `chromeRoot`/`deviceTypesRoot` (else the system dirs), PNGs cached in `cacheRoot`.
    func deviceChrome(cacheRoot: URL) -> any DeviceChromeResolving {
        DeviceChromeProvider(chromeRoot: chromeRoot ?? DeviceChromeProvider.systemChromeRoot,
                             deviceTypesRoot: deviceTypesRoot ?? DeviceChromeProvider.systemDeviceTypesRoot,
                             cache: DeviceChromeCache(root: cacheRoot))
    }
}
