import Foundation
import Observation
import ServiceManagement

/// What `DaemonLauncher` needs from `SMAppService`, so registration logic is tested without launchd.
@MainActor
protocol ServiceRegistration {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() async throws
}

extension SMAppService: @MainActor ServiceRegistration {}

/// How `launchctl` exited and what it printed on stdout. An integer literal is a status with no output.
struct LaunchctlResult: Sendable, Equatable, ExpressibleByIntegerLiteral {
    var status: Int32
    var output = ""

    init(status: Int32, output: String = "") {
        self.status = status
        self.output = output
    }

    init(integerLiteral status: Int32) { self.init(status: status) }
}

/// Registers this build's embedded `percolatord` as a LaunchAgent (Debug and Release have distinct labels and plists).
/// The conformance lives here: `DaemonReplacing` is `Sendable`, which only the class's own file may declare.
@MainActor @Observable
final class DaemonLauncher: DaemonReplacing {
    enum State: Equatable {
        case enabled
        /// The person has to allow Percolator's background service in System Settings → Login Items.
        case requiresApproval
        case failed(String)
        /// launchd's job stayed broken after re-registering it; only the Login Items toggle is left (#1242).
        case repairFailed
    }

    /// What `launchctl print` says about the job. `notLoaded` and `spawnFailing` are broken jobs (#1242).
    enum JobHealth: Equatable { case notLoaded, running, spawnFailing, other }

    /// Where registration stands; nil until `ensureRegistered` or `refreshStatus` has run.
    private(set) var state: State?

    /// What a failed repair left, shown instead of `.enabled` while the service still reports enabled and until a job
    /// is seen running (the person may have fixed it in Login Items).
    @ObservationIgnored private var repairFailure: State?
    /// One repair per launch, and one more per `allowRepair()` (each Start Daemon), so a job that stays broken
    /// never loops through unregister/register.
    @ObservationIgnored private var mayRepair = true

    @ObservationIgnored private let service: any ServiceRegistration
    /// Runs `launchctl` with these arguments and returns its exit status and stdout; tests pass a fake.
    @ObservationIgnored private let launchctl: @Sendable ([String]) async -> LaunchctlResult

    init(
        service: any ServiceRegistration = SMAppService.agent(plistName: DaemonIdentity.plistName),
        launchctl: @escaping @Sendable ([String]) async -> LaunchctlResult = DaemonLauncher.runLaunchctl
    ) {
        self.service = service
        self.launchctl = launchctl
    }

    /// Registers the agent unless it already is; reports where that leaves it. Launch only: registering again on
    /// every activation would undo a person turning the agent off in Login Items.
    @discardableResult
    func ensureRegistered() -> State {
        let result: State
        switch service.status {
        case .enabled:
            result = currentStatus()
        case .requiresApproval:
            result = .requiresApproval
        case .notRegistered, .notFound:
            // `.notFound` can also be reported before the first registration, so registering is the only way to know
            // whether the plist is really missing from the bundle.
            let missing = service.status == .notFound
            do {
                try service.register()
                result = currentStatus()
            } catch {
                result = .failed(missing ? Self.missingPlist : error.localizedDescription)
            }
        @unknown default:
            result = .failed("Unknown service status")
        }
        state = result
        return result
    }

    /// Reads the service's status without registering anything (e.g. the person approved it in System Settings).
    func refreshStatus() {
        state = currentStatus()
    }

    /// Replaces a daemon of the wrong version: unregistering stops it, registering loads the bundled one.
    /// Registering right after unregistering can leave the job loaded but never spawned (`runs = 0`; the app then
    /// reconnects forever, as after Cmd+R from Xcode), so it ends with a kickstart, which spawns the job if it isn't
    /// running. Unregistering stops the daemon's live terminals and agents without warning; only the version-mismatch
    /// path calls this. A failure lands in `state` so the banner can show it.
    func restart(uid: uid_t = getuid()) async {
        do {
            try await service.unregister()
            try service.register()
            repairFailure = nil
            state = currentStatus()
            if state == .enabled { _ = await launchctl(["kickstart", "-k", Self.target(uid: uid)]) }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Restarts the running daemon in place (`launchctl kickstart -k`, which launchd answers by killing it and starting
    /// the same registered job again). Unlike `restart()` it never unregisters, so Login Items stay as the person left
    /// them; if the job isn't loaded it falls back to registering, then `settle` repairs a broken job. Live terminals
    /// and agents restart.
    func kickstart(uid: uid_t = getuid()) async {
        let status = await launchctl(["kickstart", "-k", Self.target(uid: uid)]).status
        await settle(kicked: status == 0, uid: uid)
    }

    /// Starts the registered job if it isn't running (`launchctl kickstart` without `-k`: a running daemon is left
    /// alone), e.g. after the menu bar's Quit Daemon. If the job isn't loaded it falls back to registering, then
    /// `settle` repairs a broken job.
    func start(uid: uid_t = getuid()) async {
        let status = await launchctl(["kickstart", Self.target(uid: uid)]).status
        await settle(kicked: status == 0, uid: uid)
    }

    /// This Mac's daemon answered, so the job runs: a failed repair's state is over (the person fixed it in Login Items).
    func daemonConnected() {
        guard repairFailure != nil else { return }
        repairFailure = nil
        refreshStatus()
    }

    /// Lets the next broken job be repaired again: a new attempt (Start Daemon), not a retry within one.
    func allowRepair() {
        mayRepair = true
    }

    /// After a kickstart: registers if it failed, then checks the job. `SMAppService` can report `.enabled` while
    /// launchd's job is missing or points at a stale BTM entry and fails every spawn (`last exit code = 78`); the
    /// kickstart and registering again can't fix that, only unregister + register can (#1242). A running job is never
    /// unregistered: that keeps the person's Login Items choice.
    private func settle(kicked: Bool, uid: uid_t) async {
        if kicked { refreshStatus() } else { ensureRegistered() }
        guard service.status == .enabled else { return }
        switch Self.health(await launchctl(["print", Self.target(uid: uid)])) {
        case .running:
            repairFailure = nil
            state = currentStatus()
        case .other:
            break
        case .notLoaded, .spawnFailing:
            if mayRepair { await repair(uid: uid) }
        }
    }

    /// Unregister + register + kickstart, as `restart()`, once; a job still broken afterwards is `.repairFailed`.
    private func repair(uid: uid_t) async {
        mayRepair = false
        do {
            try await service.unregister()
            try service.register()
        } catch {
            repairFailure = .failed(error.localizedDescription)
            state = repairFailure
            return
        }
        repairFailure = nil
        guard currentStatus() == .enabled else {
            state = currentStatus()
            return
        }
        _ = await launchctl(["kickstart", "-k", Self.target(uid: uid)])
        switch Self.health(await launchctl(["print", Self.target(uid: uid)])) {
        case .notLoaded, .spawnFailing: repairFailure = .repairFailed
        case .running, .other: break
        }
        state = currentStatus()
    }

    /// Reads `launchctl print gui/<uid>/<label>`: a failed print = not loaded; a pid = running; otherwise a spawn that
    /// failed (`state = spawn failed`, or `last exit code = 78`: EX_CONFIG, launchd couldn't find or run the program).
    /// Only the job's own keys count (one tab deep; nested dictionaries such as coalitions have their own `state`).
    static func health(_ result: LaunchctlResult) -> JobHealth {
        guard result.status == 0 else { return .notLoaded }
        var hasPID = false
        var spawnFailed = false
        for line in result.output.split(separator: "\n") {
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t") else { continue }
            let entry = line.dropFirst().trimmingCharacters(in: .whitespaces)
            if entry.hasPrefix("pid = ") { hasPID = true }
            if entry.hasSuffix("state = spawn failed") || entry == "last exit code = 78" || entry.hasPrefix("last exit code = 78:") {
                spawnFailed = true
            }
        }
        if hasPID { return .running }
        return spawnFailed ? .spawnFailing : .other
    }

    private static func target(uid: uid_t) -> String { "gui/\(uid)/\(DaemonIdentity.label)" }

    nonisolated static func runLaunchctl(_ arguments: [String]) async -> LaunchctlResult {
        await Task.detached { () -> LaunchctlResult in
            let process = Process()
            let stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = arguments
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                // Read to EOF before waiting: a `print` larger than the pipe buffer would block launchctl otherwise.
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return LaunchctlResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
            } catch {
                return -1
            }
        }.value
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static let missingPlist = "The agent's plist is missing from the app bundle"

    func restart() async { await restart(uid: getuid()) }

    private func currentStatus() -> State {
        switch service.status {
        case .enabled: repairFailure ?? .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .failed(Self.missingPlist)
        default: .failed("The background service is not registered")
        }
    }
}
