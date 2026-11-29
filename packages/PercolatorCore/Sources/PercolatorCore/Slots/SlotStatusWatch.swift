import Foundation
import SlotsClient

/// Starts the `xcslot watch --json` stream `SlotMonitor` supervises (ADR 0030): xcslot computes positions and holds, the
/// daemon only maps them to sessions.
protocol SlotStatusWatching: Sendable {
    /// One watch under `environment`: the store (`XCSLOT_HOME`), budgets and memory gate.
    func start(environment: [String: String]) throws -> SlotWatchChild
}

/// No `xcslot` is bundled next to the daemon.
struct XcslotMissing: Error, CustomStringConvertible {
    var description: String { "no xcslot binary next to percolatord" }
}

/// A started watch: its lines (ending when it does), how to stop it, and why it ended (for the log).
struct SlotWatchChild: Sendable {
    let lines: AsyncStream<String>
    let stop: @Sendable () -> Void
    let ended: @Sendable () -> String
}

/// The bundled `xcslot watch --json --api 1` as a child process (`XcslotChild`, SIGTERM to stop; it also exits with
/// the daemon).
struct XcslotStatusWatch: SlotStatusWatching {
    let binary: URL?

    func start(environment: [String: String]) throws -> SlotWatchChild {
        guard let binary else { throw XcslotMissing() }
        let child = try XcslotChild(
            binary: binary, arguments: ["watch", "--json", "--api", "\(SlotsAPI.current)"], environment: environment
        )
        return SlotWatchChild(lines: child.lines, stop: { child.terminate() }, ended: {
            let exit = child.exit.map { "\($0)" } ?? "running"
            let stderr = child.stderrTail
            return stderr.isEmpty ? exit : "\(exit): \(stderr)"
        })
    }
}
