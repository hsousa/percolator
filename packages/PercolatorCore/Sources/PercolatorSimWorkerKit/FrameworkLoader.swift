import Foundation

/// dlopen handles of the private frameworks the worker drives. Never closed: they live as long as the process.
public struct LoadedFrameworks: @unchecked Sendable {
    public let coreSimulator: UnsafeMutableRawPointer?
    public let simulatorKit: UnsafeMutableRawPointer?
}

/// Loads the private simulator frameworks. Missing frameworks are normal (no Xcode, SDK change): the result is nil
/// and the worker reports fewer capabilities. Never throws, never crashes.
public enum FrameworkLoader {
    public static let coreSimulatorPath = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator"

    /// SimulatorKit moved between Xcode releases: the toolchain's own `Library/PrivateFrameworks`, and the older
    /// `SharedFrameworks` next to `Developer`. Order is the probe order. An empty developer dir
    /// (xcode-select failed) yields CoreSimulator only: never a relative `/Library/…` guess.
    public static func candidatePaths(developerDir: String) -> [String] {
        guard !developerDir.isEmpty else { return [coreSimulatorPath] }
        let dir = developerDir.hasSuffix("/") ? String(developerDir.dropLast()) : developerDir
        return [
            coreSimulatorPath,
            "\(dir)/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit",
            "\(dir)/../SharedFrameworks/SimulatorKit.framework/SimulatorKit",
        ]
    }

    /// dlopens CoreSimulator and the first SimulatorKit that opens. nil when neither opens.
    public static func load(developerDir: String) -> LoadedFrameworks? {
        let paths = candidatePaths(developerDir: developerDir)
        let core = dlopen(paths[0], RTLD_NOW)
        var kit: UnsafeMutableRawPointer?
        for path in paths.dropFirst() {
            kit = dlopen(path, RTLD_NOW)
            if kit != nil { break }
        }
        guard core != nil || kit != nil else { return nil }
        return LoadedFrameworks(coreSimulator: core, simulatorKit: kit)
    }
}

/// `xcode-select -p`, run with an empty environment and a `timeout` deadline (process group SIGTERM/SIGKILL, via
/// `ProcessCommandRunner`). Empty string when unavailable, timed out or not an absolute path. Blocking: callers keep it
/// off the cooperative pool (`WorkerOpTable` primes it on a GCD thread; the runner resolves it on its own GCD thread).
public enum DeveloperDirectory {
    public static let timeout: Duration = .seconds(10)

    /// `resolve()` once per process, shared by the op table, the helpers' runners and the fold screens (each resolving
    /// on its own would run its own `xcode-select` inside `hello`, up to `timeout` each).
    public static let shared: @Sendable () -> String = { once.value }
    private static let once = Lazy<String>(resolve)

    public static func resolve() -> String {
        let runner = ProcessCommandRunner(developerDir: { "" })
        guard let result = try? runner.runBlocking("/usr/bin/xcode-select", ["-p"], timeout: timeout),
              result.status == 0 else { return "" }
        let path = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? path : ""
    }
}
