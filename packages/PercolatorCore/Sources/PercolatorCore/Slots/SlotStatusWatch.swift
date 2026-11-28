import Foundation
import Slots
import SlotsClient

/// Starts the `xcslot watch --json` stream `SlotMonitor` supervises (ADR 0030): xcslot computes positions and holds, the
/// daemon only maps them to sessions.
protocol SlotStatusWatching: Sendable {
    /// One watch on `store` (its root picks the `XCSLOT_HOME`) under `environment` (budgets, memory gate).
    func start(store: SlotStore, environment: [String: String]) throws -> SlotWatchChild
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
    let binary: URL

    func start(store: SlotStore, environment: [String: String]) throws -> SlotWatchChild {
        let child = try XcslotChild(
            binary: binary, arguments: ["watch", "--json", "--api", "\(SlotsAPI.current)"],
            environment: Self.environment(store: store, base: environment)
        )
        return SlotWatchChild(lines: child.lines, stop: { child.terminate() }, ended: {
            let exit = child.exit.map { "\($0)" } ?? "running"
            let stderr = child.stderrTail
            return stderr.isEmpty ? exit : "\(exit): \(stderr)"
        })
    }

    /// `base` with `XCSLOT_HOME` = the store's folder (never an inherited one) and `XCSLOT_LIVENESS=pid` for a pid-liveness
    /// store (DEBUG UI tests write tickets without holding their locks).
    static func environment(store: SlotStore, base: [String: String]) -> [String: String] {
        var environment = base
        environment["XCSLOT_HOME"] = store.root.deletingLastPathComponent().path
        environment["XCSLOT_LIVENESS"] = store.liveness == .pidAlive ? "pid" : nil
        return environment
    }
}

/// The same loop in process (`StatusWatch`) when no `xcslot` is bundled (`swift test`, `swift run percolatord`). Goes
/// with Core's `Slots` dependency (#1062).
struct InProcessStatusWatch: SlotStatusWatching {
    var interval: Duration = .seconds(2)
    /// Tests: runs on the watch queue before its sources open (a slow start).
    var beforeArming: (@Sendable () -> Void)?

    func start(store: SlotStore, environment: [String: String]) throws -> SlotWatchChild {
        let (lines, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(64))
        let watch = StatusWatch(store: store, environment: environment, interval: interval, beforeArming: beforeArming) { line in
            if case .terminated = continuation.yield(line) { return false }
            return true
        }
        return SlotWatchChild(
            lines: lines,
            stop: {
                watch.stop()
                continuation.finish()
            },
            ended: { "stopped" }
        )
    }
}
