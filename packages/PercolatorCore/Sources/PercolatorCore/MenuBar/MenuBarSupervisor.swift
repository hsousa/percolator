import Foundation
import os

/// The menu bar helper's relaunch delays: 1 s doubling to 60 s, back to 1 s once a launch stayed up for 60 s. The first
/// delay (1 s) is longer than `ShutdownCoordinator.defaultRequestGrace`, so a helper that quits on `daemon.stopping` is
/// not relaunched before the stop cancels the supervisor.
struct RelaunchBackoff: Equatable, Sendable {
    static let initial: Duration = .seconds(1)
    static let maximum: Duration = .seconds(60)
    static let stableAfter: Duration = .seconds(60)
    private var next: Duration = initial

    mutating func delay(afterRunning uptime: Duration) -> Duration {
        if uptime >= Self.stableAfter { next = Self.initial }
        let delay = next
        next = min(next * 2, Self.maximum)
        return delay
    }
}

/// Runs the menu bar helper app (`--menu-bar`, #110) as the daemon's child, through `ManagedProcess` (its own process
/// group, an explicit environment), so it lives exactly as long as the daemon: an unexpected exit relaunches it after
/// `RelaunchBackoff`; `stop()` (daemon shutdown) ends it and never relaunches it. A missing or non-executable path, or
/// a helper that exits with `versionMismatchExitCode`, is logged once and the supervisor gives up; nothing here can
/// affect the rest of the daemon.
public actor MenuBarSupervisor<C: Clock> where C.Duration == Duration {
    static var keptEnvironmentKeys: Set<String> { ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG", "PERCOLATOR_HOME"] }
    /// How long `stop()` waits after SIGTERM before SIGKILLing the helper's group.
    static var stopGrace: Duration { .seconds(2) }
    /// The helper's exit status after it met a daemon of another version: `EX_PROTOCOL` (76, sysexits). The helper
    /// (`MenuBarHelperModel.versionMismatchExitCode` in the Mac app's Shared sources, which Core can't import) uses the
    /// same constant under the same name. A relaunch would meet the same daemon, so this exit is logged once and the
    /// supervisor gives up until the daemon restarts; any other exit is relaunched.
    static var versionMismatchExitCode: Int32 { Int32(EX_PROTOCOL) }
    private static var logger: Logger { Logger(subsystem: "dev.percolator.daemon", category: "menu-bar") }

    private let executable: URL
    private let environment: [String: String]
    private let workingDirectory: URL
    private let registry: ProcessGroupRegistry
    private let clock: C
    private let log: @Sendable (String) -> Void
    private let outputHighWater: Int
    private var loop: Task<Void, Never>?
    private var process: ManagedProcess?
    private var stopped = false
    private var gaveUp = false
    private(set) var launches = 0
    private(set) var delays: [Duration] = []

    var isRunning: Bool { loop != nil && !gaveUp && !stopped }

    init(
        executable: URL, environment: [String: String], workingDirectory: URL, registry: ProcessGroupRegistry, clock: C,
        log: @escaping @Sendable (String) -> Void, outputHighWater: Int = ManagedProcess.defaultOutputHighWater
    ) {
        self.executable = executable
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.registry = registry
        self.clock = clock
        self.log = log
        self.outputHighWater = outputHighWater
    }

    /// The environment the helper gets: only these keys of the daemon's.
    public static func environment(from daemon: [String: String]) -> [String: String] {
        daemon.filter { keptEnvironmentKeys.contains($0.key) }
    }

    /// Starts the supervision loop (after `Daemon.start()`: the socket listens). A no-op once running, stopped or given up.
    public func start() {
        guard loop == nil, !stopped, !gaveUp else { return }
        loop = Task { await run() }
    }

    /// Stops the helper (SIGTERM, then its group's SIGKILL after a grace) and never relaunches it. Waits for the loop.
    public func stop() async {
        stopped = true
        loop?.cancel()
        if let process { await process.terminate(grace: Self.stopGrace) }
        await loop?.value
    }

    private func run() async {
        var backoff = RelaunchBackoff()
        let configuration = ProcessConfiguration(executable: executable, arguments: [], environment: environment, currentDirectory: workingDirectory)
        while !Task.isCancelled, !stopped {
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                gaveUp = true
                log("menu bar helper missing or not executable: \(executable.path)")
                return
            }
            let started = clock.now
            do {
                let launched = try ManagedProcess.launch(configuration, outputHighWater: outputHighWater, registry: registry)
                process = launched
                launches += 1
                // Nothing reads the helper's stdout; drain it so it can never block on a full pipe.
                let drain = Task.detached { for await _ in launched.output {} }
                let termination = await launched.waitForExit()
                drain.cancel()
                process = nil
                if stopped || Task.isCancelled { return }
                if termination == .exited(Self.versionMismatchExitCode) {
                    gaveUp = true
                    log("menu bar helper found a daemon of another version; not relaunched until the daemon restarts")
                    return
                }
                log("menu bar helper exited (\(termination)); relaunching")
            } catch {
                log("menu bar helper failed to start: \(error)")
            }
            let delay = backoff.delay(afterRunning: started.duration(to: clock.now))
            delays.append(delay)
            do { try await clock.sleep(for: delay) } catch { return }
        }
    }
}

extension MenuBarSupervisor where C == ContinuousClock {
    /// The daemon's helper: its environment's kept keys, the home directory as cwd, the shared registry (so the
    /// shutdown watchdog and the next start's orphan reaping cover it), the os log.
    public init(executable: URL) {
        let logger = Self.logger
        self.init(
            executable: executable, environment: Self.environment(from: ProcessInfo.processInfo.environment),
            workingDirectory: FileManager.default.homeDirectoryForCurrentUser, registry: .shared, clock: ContinuousClock(),
            log: { logger.info("\($0, privacy: .public)") }
        )
    }
}
