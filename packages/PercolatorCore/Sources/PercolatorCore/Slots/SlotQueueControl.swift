import Foundation
import os
import Slots
import SlotsClient

/// One `xcslot status|prioritize|cancel|budget|timelines --json` call (ADR 0030, #1058, #1078, #1059): how the daemon
/// reads the queue and the retained timelines on demand and acts on the queue. Every store write, signal and `live/` read
/// is xcslot's.
enum SlotQueueRequest: Sendable, Equatable {
    case status
    /// `worktree` and `exclude` canonical.
    case prioritize(worktree: String, minutes: Int, exclude: [String])
    case cancel(jobID: String)
    case budget(pool: String, budget: Int)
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
        case .timelines: return ["timelines"] + api
        }
    }
}

/// Runs queue requests on a store. Production: the bundled `xcslot` (`XcslotQueueControl`); without one (`swift test`,
/// `swift run`), in process (`InProcessQueueControl`, goes with #1062). Tests: a fake.
protocol SlotQueueControl: Sendable {
    /// The command's whole stdout; nil when it couldn't be run at all (no answer).
    func run(_ request: SlotQueueRequest, store: SlotStore, environment: [String: String]) async -> Data?
}

/// The bundled `xcslot` as a child per call, in the watch's environment (the store's `XCSLOT_HOME`).
struct XcslotQueueControl: SlotQueueControl {
    let binary: URL
    var runner: any CommandRunning = ProcessRunner()
    /// A call only waits for a store lock (a pool's, or `config.json`'s).
    static let timeout = Duration.seconds(60)
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")

    func run(_ request: SlotQueueRequest, store: SlotStore, environment: [String: String]) async -> Data? {
        do {
            let result = try await runner.run(
                binary, arguments: request.arguments, currentDirectory: nil,
                environment: XcslotStatusWatch.environment(store: store, base: environment), timeout: Self.timeout)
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

/// The same documents in process (`QueueAPI`).
struct InProcessQueueControl: SlotQueueControl {
    func run(_ request: SlotQueueRequest, store: SlotStore, environment: [String: String]) async -> Data? {
        await BlockingIO.runToCompletion { Self.answer(request, store: store, environment: environment) }
    }

    /// Blocks (flocks).
    static func answer(_ request: SlotQueueRequest, store: SlotStore, environment: [String: String]) -> Data? {
        let line: String?
        switch request {
        case .status:
            line = try? SlotsAPI.line(QueueAPI.status(store: store, environment: environment))
        case .prioritize(let worktree, let minutes, let exclude):
            line = Self.line(QueueAPI.prioritize(worktree: worktree, duration: .seconds(minutes * 60), exclude: exclude, store: store))
        case .cancel(let jobID):
            line = SlotsJobID.parse(jobID).flatMap { Self.line(QueueAPI.cancel(pool: $0.pool, seq: $0.seq, store: store)) }
        case .budget(let pool, let budget):
            line = Self.line(QueueAPI.setBudget(pool: pool, budget: budget, store: store))
        case .timelines:
            let live = store.root.appending(path: Timeline.directory, directoryHint: .isDirectory)
            line = try? SlotsAPI.line(SlotsTimelines(timelines: TimelineRead.summaries(live: live)))
        }
        return line.map { Data(($0 + "\n").utf8) }
    }

    private static func line(_ result: Result<some Encodable, SlotsQueueError>) -> String? {
        switch result {
        case .success(let document): try? SlotsAPI.line(document)
        case .failure(let error): try? SlotsAPI.line(error)
        }
    }
}
