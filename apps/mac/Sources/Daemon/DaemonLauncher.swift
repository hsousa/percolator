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

/// Registers this build's embedded `percolatord` as a LaunchAgent (Debug and Release have distinct labels and plists).
/// The conformance lives here: `DaemonReplacing` is `Sendable`, which only the class's own file may declare.
@MainActor @Observable
final class DaemonLauncher: DaemonReplacing {
    enum State: Equatable {
        case enabled
        /// The person has to allow Percolator's background service in System Settings → Login Items.
        case requiresApproval
        case failed(String)
    }

    /// Where registration stands; nil until `ensureRegistered` or `refreshStatus` has run.
    private(set) var state: State?

    @ObservationIgnored private let service: any ServiceRegistration
    /// Runs `launchctl` with these arguments and returns its exit status; tests pass a fake.
    @ObservationIgnored private let launchctl: @Sendable ([String]) async -> Int32

    init(
        service: any ServiceRegistration = SMAppService.agent(plistName: DaemonIdentity.plistName),
        launchctl: @escaping @Sendable ([String]) async -> Int32 = DaemonLauncher.runLaunchctl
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
            result = .enabled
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
            state = currentStatus()
            if state == .enabled { _ = await launchctl(["kickstart", "-k", Self.target(uid: uid)]) }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Restarts the running daemon in place (`launchctl kickstart -k`, which launchd answers by killing it and starting
    /// the same registered job again). Unlike `restart()` it never unregisters, so Login Items stay as the person left
    /// them; if the job isn't loaded it falls back to registering. Live terminals and agents restart.
    func kickstart(uid: uid_t = getuid()) async {
        let status = await launchctl(["kickstart", "-k", Self.target(uid: uid)])
        if status != 0 { ensureRegistered() } else { refreshStatus() }
    }

    /// Starts the registered job if it isn't running (`launchctl kickstart` without `-k`: a running daemon is left
    /// alone), e.g. after the menu bar's Quit Daemon. If the job isn't loaded it falls back to registering.
    func start(uid: uid_t = getuid()) async {
        let status = await launchctl(["kickstart", Self.target(uid: uid)])
        if status != 0 { ensureRegistered() } else { refreshStatus() }
    }

    private static func target(uid: uid_t) -> String { "gui/\(uid)/\(DaemonIdentity.label)" }

    nonisolated static func runLaunchctl(_ arguments: [String]) async -> Int32 {
        await Task.detached { () -> Int32 in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus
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
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .failed(Self.missingPlist)
        default: .failed("The background service is not registered")
        }
    }
}
