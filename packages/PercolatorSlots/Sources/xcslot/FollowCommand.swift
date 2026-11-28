import Darwin
import Dispatch
import Foundation
import Slots
import SlotsClient

/// `xcslot follow <pool>:<seq> --json [--api N] [--after CURSOR]` and `xcslot timelines --json` (ADR 0030, #1059): the
/// only way a client reads `live/` (ADR 0013). `follow`: a `snapshot` line (none with `--after`), then `delta` lines until
/// the one carrying `ended` (exit 0). Writes block: a reader that stops reading holds the follow back and its next
/// delta carries everything since. No timeline: one `kind: error` `notFound` line, exit 1. Exits 0 on EPIPE or its
/// parent's exit.
enum FollowCommand {
    static func follow(pool: String, seq: UInt64, api: Int?, after: TimelineCursor?, environment: [String: String]) async -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        signal(SIGPIPE, SIG_IGN)
        guard let parentExit = ParentExit.arm(queue: .global()) else { return ExitCode.ok }
        defer { parentExit.cancel() }
        let jobID = "\(pool):\(seq)"
        let live = SlotStore.defaultRoot(environment: environment).appending(path: Timeline.directory, directoryHint: .isDirectory)
        guard let dir = TimelineRead.find(live: live, pool: pool, seq: seq) else {
            let error = SlotsQueueError(code: .notFound, message: "No timeline for job \(jobID)")
            _ = StdoutLines.write((try? SlotsAPI.line(error)) ?? #"{"api":1,"code":"notFound","kind":"error","message":""}"#)
            return ExitCode.failure
        }
        let follow = await TimelineFollow.start(dir: dir, jobID: jobID, after: after)
        defer { follow.stop() }
        if let snapshot = follow.snapshot, let stop = emit({ try TimelineLine.line(snapshot) }) { return stop }
        while let delta = await follow.next() {
            if let stop = emit({ try TimelineLine.line(delta) }) { return stop }
        }
        return ExitCode.ok
    }

    static func timelines(api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let live = SlotStore.defaultRoot(environment: environment).appending(path: Timeline.directory, directoryHint: .isDirectory)
        guard let line = try? SlotsAPI.line(SlotsTimelines(timelines: TimelineRead.summaries(live: live))) else { return ExitCode.failure }
        Console.out(line)
        return ExitCode.ok
    }

    /// The exit code to stop with: 0 once stdout is gone; 1 (after a `failed` error line) for a line that can't be
    /// encoded, never skipped silently (a reader waiting for a snapshot would wait forever). Nil: written.
    private static func emit(_ encode: () throws -> String) -> Int32? {
        do {
            return StdoutLines.write(try encode()) ? nil : ExitCode.ok
        } catch {
            let failed = SlotsQueueError(code: .failed, message: "Couldn't encode the timeline: \(error)")
            _ = StdoutLines.write((try? SlotsAPI.line(failed)) ?? #"{"api":1,"code":"failed","kind":"error","message":""}"#)
            return ExitCode.failure
        }
    }
}
