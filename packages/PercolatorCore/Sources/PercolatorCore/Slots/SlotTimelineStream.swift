import Foundation
import Slots
import SlotsClient
import Synchronization

/// Starts one `xcslot follow <job> --json` stream (ADR 0030, #1059): the daemon's only way to read a timeline; it never
/// opens a file under `live/`.
protocol SlotTimelineStreaming: Sendable {
    /// `after`: a cursor from an earlier line (resume: no snapshot line). Throws when it can't be started.
    func follow(jobID: String, after: String?, store: SlotStore, environment: [String: String]) throws -> SlotWatchChild
}

/// The bundled `xcslot follow` as a child, in pull mode: a consumer that doesn't ask for a line holds xcslot back on
/// its writes (no buffering in the daemon, nothing dropped); its next delta carries everything since.
struct XcslotTimelineStream: SlotTimelineStreaming {
    let binary: URL
    /// A snapshot can hold up to 4 reads x 4 MiB per file plus 500 lines (escaping inflates them).
    static let maxLineBytes = 64 << 20

    static func arguments(jobID: String, after: String?) -> [String] {
        ["follow", jobID, "--json", "--api", "\(SlotsAPI.current)"] + (after.map { ["--after", $0] } ?? [])
    }

    func follow(jobID: String, after: String?, store: SlotStore, environment: [String: String]) throws -> SlotWatchChild {
        let child = try XcslotChild(
            binary: binary, arguments: Self.arguments(jobID: jobID, after: after),
            environment: XcslotStatusWatch.environment(store: store, base: environment), pull: true, maxLineBytes: Self.maxLineBytes
        )
        return SlotWatchChild(lines: child.lines, stop: { child.terminate() }, ended: {
            let exit = child.exit.map { "\($0)" } ?? "running"
            let stderr = child.stderrTail
            return stderr.isEmpty ? exit : "\(exit): \(stderr)"
        })
    }
}

/// The same lines in process (`Slots.TimelineFollow`) when no `xcslot` is bundled (`swift test`, `swift run percolatord`).
/// Pull-based too. Goes with Core's `Slots` dependency (#1062).
struct InProcessTimelineStream: SlotTimelineStreaming {
    var pollInterval: Duration = TimelineFollow.pollInterval
    /// Paces deltas like xcslot's 250 ms batch (`SlotMonitor`'s injected clock).
    var clock: any Clock<Duration> = ContinuousClock()

    func follow(jobID: String, after: String?, store: SlotStore, environment: [String: String]) throws -> SlotWatchChild {
        let lines = InProcessFollowLines(
            jobID: jobID, after: after, live: store.root.appending(path: Timeline.directory, directoryHint: .isDirectory),
            pollInterval: pollInterval, clock: clock
        )
        return SlotWatchChild(lines: AsyncStream(unfolding: { await lines.next() }), stop: { lines.stop() }, ended: { "stopped" })
    }
}

/// `xcslot follow`'s output, produced on demand.
private final class InProcessFollowLines: @unchecked Sendable {
    private let jobID: String
    private let after: String?
    private let live: URL
    private let pollInterval: Duration
    private let clock: any Clock<Duration>
    private let state = Mutex<(follow: TimelineFollow?, stopped: Bool)>((nil, false))
    // Only the one consumer.
    private var started = false

    init(jobID: String, after: String?, live: URL, pollInterval: Duration, clock: any Clock<Duration>) {
        self.jobID = jobID
        self.after = after
        self.live = live
        self.pollInterval = pollInterval
        self.clock = clock
    }

    func next() async -> String? {
        guard !state.withLock({ $0.stopped }) else { return nil }
        if !started {
            started = true
            // Like the CLI's usage error: never a fresh snapshot for a cursor it can't read.
            let cursor = after.flatMap(TimelineCursor.init(text:))
            if after != nil, cursor == nil {
                return try? SlotsAPI.line(SlotsQueueError(code: .failed, message: "Invalid cursor \(after ?? "")"))
            }
            guard let job = SlotsJobID.parse(jobID), let dir = await BlockingIO.runToCompletion({ [live] in
                TimelineRead.find(live: live, pool: job.pool, seq: job.seq)
            }) else {
                return try? SlotsAPI.line(SlotsQueueError(code: .notFound, message: "No timeline for job \(jobID)"))
            }
            let follow = await TimelineFollow.start(dir: dir, jobID: jobID, after: cursor, pollInterval: pollInterval, clock: clock)
            let stopped = state.withLock { state in
                state.follow = follow
                return state.stopped
            }
            if stopped { follow.stop() }
            if let snapshot = follow.snapshot { return try? TimelineLine.line(snapshot) }
        }
        guard let follow = state.withLock({ $0.follow }), let delta = await follow.next() else { return nil }
        return try? TimelineLine.line(delta)
    }

    func stop() {
        let follow = state.withLock { state in
            state.stopped = true
            return state.follow
        }
        follow?.stop()
    }
}
