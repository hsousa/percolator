import Foundation
import os
import SlotsClient

/// One `xcslot shims … --json` call (ADR 0030): the daemon never writes or reads shim files' contents itself.
enum ShimsRequest: Sendable, Equatable {
    case install(directory: URL)
    case uninstall(directory: URL)
    /// The user's own shim directory (`xcslot shims install` with no directory), by the daemon process's environment.
    case userStatus
    /// Install or remove the user's shims (`xcslot shims install|uninstall` with no directory, #1011): written with the
    /// environment the control runs in, so the scripts bake in that store.
    case installUser
    case uninstallUser

    var arguments: [String] {
        let api = ["--json", "--api", "\(SlotsAPI.current)"]
        switch self {
        case .install(let directory): return ["shims", "install", directory.path] + api
        case .uninstall(let directory): return ["shims", "uninstall", directory.path] + api
        case .userStatus: return ["shims", "status"] + api
        case .installUser: return ["shims", "install"] + api
        case .uninstallUser: return ["shims", "uninstall"] + api
        }
    }
}

/// Runs shim requests. Production: the bundled `xcslot` (`XcslotShimsControl`); none without one. Tests: a fake.
protocol ShimsControl: Sendable {
    /// The command's whole stdout; nil when it couldn't be run at all (no answer).
    func run(_ request: ShimsRequest) async -> Data?
}

/// The bundled `xcslot` as a child per call, in the daemon process's environment (never the injected or login-shell one,
/// which may never answer: the user shim directory is this process's).
struct XcslotShimsControl: ShimsControl {
    let binary: URL
    var runner: any CommandRunning = ProcessRunner()
    var environment: [String: String] = ProcessInfo.processInfo.environment
    static let timeout = Duration.seconds(30)
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")

    func run(_ request: ShimsRequest) async -> Data? {
        do {
            let result = try await runner.run(
                binary, arguments: request.arguments, currentDirectory: nil, environment: environment, timeout: Self.timeout)
            if result.status != 0 {
                Self.logger.notice("xcslot shims exited \(result.status): \(String(result.stderr.suffix(500)))")
            }
            return Data(result.stdout.utf8)
        } catch {
            Self.logger.error("xcslot shims failed: \(String(describing: error))")
            return nil
        }
    }

    /// Whether the user's shim directory holds xcslot's shims; nil = unknown (no `xcslot`, or no readable answer).
    static func userShimsInstalled(_ control: (any ShimsControl)?) async -> Bool? {
        guard let output = await control?.run(.userStatus),
              case .value(let status) = SlotsQueueReply<SlotsShimsStatus>.decode(output, kind: SlotsShimsStatus.kind)
        else { return nil }
        return status.installed
    }
}

/// `HostSettings.userShimsInstalled` for readers that must not wait (startup, a hello): answers what the last
/// `shims status` read and reads again behind, one at a time.
actor UserShimsProbe {
    private let control: (any ShimsControl)?
    private var last: Bool?
    private var reading = false
    private var generation = 0
    private var changed: (@Sendable () async -> Void)?

    init(control: (any ShimsControl)?) { self.control = control }

    /// What a read that changed the answer runs.
    func onChange(_ action: @escaping @Sendable () async -> Void) { changed = action }

    func read() -> Bool? {
        if let control, !reading {
            reading = true
            Task { await refresh(control) }
        }
        return last
    }

    /// Reads now, after the shims were changed, and reports a change like a background read. A read already running is
    /// superseded: its answer may predate the change and is dropped.
    func reload() async {
        guard let control else { return }
        generation += 1
        reading = true
        await refresh(control)
    }

    private func refresh(_ control: any ShimsControl) async {
        let started = generation
        let installed = await XcslotShimsControl.userShimsInstalled(control)
        guard started == generation else { return }
        reading = false
        // A failed read keeps the last answer.
        guard let installed, installed != last else { return }
        last = installed
        await changed?()
    }
}
