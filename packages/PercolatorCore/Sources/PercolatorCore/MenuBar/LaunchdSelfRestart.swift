import Foundation
import Synchronization

/// Makes a requested restart actually respawn the daemon (#238). Exiting 75 relies on launchd's `KeepAlive {SuccessfulExit: false}`,
/// but launchd defers that respawn while the user's `gui/<uid>` domain is in on-demand-only mode, leaving the daemon down.
/// After the stop, a restart runs `launchctl kickstart -k gui/<uid>/<label>` against the daemon's own job: launchd answers by
/// SIGTERMing this already-stopped process (the coordinator's second-signal path then exits 1) and starts the job again.
/// Exit 75 stays as the fallback when there is no target, launchctl fails, or it hangs past `timeout`.
/// Only the first restart exit runs launchctl, so the watchdog and the normal path never both do; a later one waits for it.
/// Quit (0) and forced (1) exits never do.
public final class LaunchdSelfRestart: Sendable {
    private let target: String?
    private let timeout: TimeInterval
    private let launchctl: @Sendable ([String]) -> Int32
    private struct Attempt: Sendable {
        let done: DispatchGroup
        let deadline: DispatchTime
    }

    /// The one kickstart, once a restart exit started it.
    private let attempt = Mutex<Attempt?>(nil)

    public init(target: String?, timeout: TimeInterval = 5, launchctl: @escaping @Sendable ([String]) -> Int32 = LaunchdSelfRestart.runLaunchctl) {
        self.target = target
        self.timeout = timeout
        self.launchctl = launchctl
    }

    /// Built from this process's environment, parent and uid. `launchAgent`: started with the LaunchAgent's `--menu-bar`.
    public static func current(launchAgent: Bool) -> LaunchdSelfRestart {
        LaunchdSelfRestart(
            target: target(environment: ProcessInfo.processInfo.environment, parentPID: getppid(), uid: getuid(), launchAgent: launchAgent)
        )
    }

    /// `gui/<uid>/<label>` of the job that started this process: only for the LaunchAgent (`--menu-bar`, which only its
    /// plist passes), with launchd as parent (pid 1) and a usable label. A daemon started from a terminal inherits the
    /// terminal app's `XPC_SERVICE_NAME`, and once detached its parent is launchd too: kickstarting that label would
    /// restart the terminal app.
    public static func target(environment: [String: String], parentPID: pid_t, uid: uid_t, launchAgent: Bool) -> String? {
        guard launchAgent, parentPID == 1, let label = environment["XPC_SERVICE_NAME"], !label.isEmpty, label != "0" else { return nil }
        return "gui/\(uid)/\(label)"
    }

    /// The coordinator's exit: the first restart exit with a target starts the bounded kickstart; every restart exit
    /// (the watchdog's and the stop's can race) waits for it, until it ends or its deadline, before `terminate(code)`:
    /// ending the process earlier would let launchd tear the job down, `launchctl` with it, before the kickstart lands.
    /// Blocks the calling thread (a cooperative one for the stop's exit) on purpose: nothing else runs after this.
    public func exit(code: Int32, terminate: (Int32) -> Void) {
        if code == ShutdownCoordinator.restartExitCode, let target {
            let attempt = attempt.withLock { attempt in
                if let attempt { return attempt }
                let started = Attempt(done: DispatchGroup(), deadline: .now() + timeout)
                started.done.enter()
                let launchctl = self.launchctl
                Thread.detachNewThread {
                    _ = launchctl(["kickstart", "-k", target])
                    started.done.leave()
                }
                attempt = started
                return started
            }
            _ = attempt.done.wait(timeout: attempt.deadline)
        }
        terminate(code)
    }

    /// Runs `/bin/launchctl`; its termination status, -1 when it can't launch.
    @Sendable public static func runLaunchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
