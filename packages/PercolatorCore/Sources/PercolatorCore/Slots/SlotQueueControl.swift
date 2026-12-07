import Foundation
import os
import SlotsClient

/// One `xcslot status|prioritize|cancel|budget|cores|timelines --json` call (ADR 0030, #1058, #1078, #1059): how the daemon
/// reads the queue and the retained timelines on demand and acts on the queue. Every store write, signal and `live/` read
/// is xcslot's.
enum SlotQueueRequest: Sendable, Equatable {
    case status
    /// `worktree` and `exclude` canonical.
    case prioritize(worktree: String, minutes: Int, exclude: [String])
    case cancel(jobID: String)
    case budget(pool: String, budget: Int)
    /// `SlotsCoresPerBuild.text` (#1299).
    case cores(String)
    case timelines

    var arguments: [String] {
        let api = ["--json", "--api", "\(SlotsAPI.current)"]
        switch self {
        // No device probes: they can delay an acquirer.
        case .status: return ["status", "--no-devices"] + api
        case .prioritize(let worktree, let minutes, let exclude):
            return ["prioritize", worktree, "--minutes", "\(minutes)"] + exclude.flatMap { ["--exclude", $0] } + api
        case .cancel(let jobID): return ["cancel", jobID] + api
        case .budget(let pool, let budget): return ["budget", pool, "\(budget)"] + api
        case .cores(let value): return ["cores", value] + api
        case .timelines: return ["timelines"] + api
        }
    }
}

/// Runs queue requests on the store `environment` names. Production: the bundled `xcslot` (`XcslotQueueControl`).
/// Tests: a fake.
protocol SlotQueueControl: Sendable {
    /// The command's whole stdout; nil when it couldn't be run at all (no answer).
    func run(_ request: SlotQueueRequest, environment: [String: String]) async -> Data?
}

/// The bundled `xcslot` as a child per call, in the watch's environment; nil binary = no answer.
struct XcslotQueueControl: SlotQueueControl {
    let binary: URL?
    var runner: any CommandRunning = ProcessRunner()
    /// A call only waits for a store lock (a pool's, or `config.json`'s).
    static let timeout = Duration.seconds(60)
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")

    func run(_ request: SlotQueueRequest, environment: [String: String]) async -> Data? {
        guard let binary else { return nil }
        do {
            let result = try await runner.run(
                binary, arguments: request.arguments, currentDirectory: nil,
                environment: environment, timeout: Self.timeout)
            if result.status != 0 {
                Self.logger.notice("xcslot \(request.arguments[0]) exited \(result.status): \(String(result.stderr.suffix(500)))")
            }
            return Data(result.stdout.utf8)
        } catch {
            Self.logger.error("xcslot \(request.arguments[0]) failed: \(String(describing: error))")
            return nil
        }
    }
}
