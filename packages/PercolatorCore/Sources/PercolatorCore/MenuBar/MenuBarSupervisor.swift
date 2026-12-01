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

/// How a supervisor line is logged: `.error` for what may leave the person without the icon, `.notice` for a clean
/// exit (both persisted).
enum MenuBarLogLevel: Equatable, Sendable {
    case notice, error
}

/// Runs the menu bar helper app (`--menu-bar`, #110) as the daemon's child, through `ManagedProcess` (its own process
/// group, an explicit environment), so it lives exactly as long as the daemon: an unexpected exit relaunches it after
/// `RelaunchBackoff`, whatever its status (#1165: even a version mismatch, which may be an older daemon still on the
/// socket during a replace); `stop()` (daemon shutdown) ends it and never relaunches it. Only a missing or
/// non-executable path (nothing to relaunch) is logged once and gives up; nothing here can affect the rest of the
/// daemon. Every line is persisted (`MenuBarLogLevel`: error, a clean exit notice), so a vanished helper is
/// diagnosable afterwards.
public actor MenuBarSupervisor<C: Clock> where C.Duration == Duration {
    static var keptEnvironmentKeys: Set<String> { ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG", "PERCOLATOR_HOME"] }
    /// How long `stop()` waits after SIGTERM before SIGKILLing the helper's group.
    static var stopGrace: Duration { .seconds(2) }
    private static var logger: Logger { Logger(subsystem: "dev.percolator.daemon", category: "menu-bar") }

    private let executable: URL
    private let environment: [String: String]
    private let workingDirectory: URL
    private let registry: ProcessGroupRegistry
    private let clock: C
    private let log: @Sendable (MenuBarLogLevel, String) -> Void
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
        log: @escaping @Sendable (MenuBarLogLevel, String) -> Void, outputHighWater: Int = ManagedProcess.defaultOutputHighWater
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
                log(.error, "menu bar helper missing or not executable: \(executable.path)")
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
                log(termination == .exited(0) ? .notice : .error, "menu bar helper exited (\(termination)); relaunching")
            } catch {
                log(.error, "menu bar helper failed to start: \(error)")
            }
            let delay = backoff.delay(afterRunning: started.duration(to: clock.now))
            delays.append(delay)
            do { try await clock.sleep(for: delay) } catch { return }
        }
    }
}

extension MenuBarSupervisor where C == ContinuousClock {
    /// The daemon's helper: its environment's kept keys, the home directory as cwd, the shared registry (so the
    /// shutdown watchdog and the next start's orphan reaping cover it), the os log (persisted levels).
    public init(executable: URL) {
        let logger = Self.logger
        self.init(
            executable: executable, environment: Self.environment(from: ProcessInfo.processInfo.environment),
            workingDirectory: FileManager.default.homeDirectoryForCurrentUser, registry: .shared, clock: ContinuousClock(),
            log: { level, line in
                switch level {
                case .notice: logger.notice("\(line, privacy: .public)")
                case .error: logger.error("\(line, privacy: .public)")
                }
            }
        )
    }
}
