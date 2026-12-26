import Foundation
import os
import PercolatorProtocol
import SlotsClient
import Synchronization

/// One `slots.follow` (#706) over `xcslot follow` (#1059): the snapshot, then `next()` per delta. Pull-based: the server's
/// send loop asks for the next delta only once the previous one is sent, and the stream is read only then, so a slow
/// connection holds xcslot back (it paces <= 4/s and coalesces). A stream that ends before its `ended` line (the child
/// died) is restarted with `--after <last cursor>` after `backoff` on `clock`: no gap, no repeat. `maxRestarts` starts in a
/// row without a line, or a resume that finds no timeline (pruned), end it quietly (nil). Ends (nil) after the delta
/// carrying `ended`, on `stop()` or on cancellation. One consumer at a time.
final class SlotTimelineFollow: @unchecked Sendable {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")
    static let maxRestarts = 3

    typealias Start = @Sendable (_ after: String?) throws -> SlotWatchChild

    let snapshot: SlotTimelineSnapshot
    private let start: Start
    private let clock: any Clock<Duration>
    private let backoff: [Duration]
    private let onStop: @Sendable () -> Void
    private let state = Mutex<(child: SlotWatchChild?, stopped: Bool)>((nil, false))
    // Touched only by the one consumer.
    private var lines: AsyncStream<String>.Iterator
    private var cursor: String
    private var ended: Bool
    private var failures = 0
    /// Why the last restart failed to start (for the next log line).
    private var lastFailure: String?

    /// Starts the stream and reads its snapshot: `notFound` when xcslot has no timeline for the job, `internalError` when
    /// it can't be started or answers anything else.
    /// - Parameter jobID: the id the client asked for: every answer and push carries it, however xcslot spells it.
    /// - Parameter mergeQueue: the mark of a merge queue's run (#1609).
    static func open(
        jobID: String, clock: any Clock<Duration>, backoff: [Duration], start: @escaping Start, onStop: @escaping @Sendable () -> Void,
        mergeQueue: @Sendable (SlotTimelineMeta) async -> SlotMergeQueueCheck? = { _ in nil }
    ) async throws -> SlotTimelineFollow {
        let child: SlotWatchChild
        do {
            child = try start(nil)
        } catch {
            throw ProtocolError(code: .internalError, message: "xcslot follow didn't start: \(error)")
        }
        var lines = child.lines.makeAsyncIterator()
        while true {
            guard let line = await lines.next() else {
                child.stop()
                throw ProtocolError(code: .internalError, message: "xcslot follow ended without an answer (\(child.ended()))")
            }
            switch SlotsFollowLine.decode(line) {
            case .snapshot(let snapshot):
                var wire = Self.wire(snapshot)
                wire.jobID = jobID
                if let meta = wire.meta { wire.meta?.mergeQueue = await mergeQueue(meta) }
                return SlotTimelineFollow(
                    wire: wire, cursor: snapshot.cursor, child: child, lines: lines, start: start, clock: clock, backoff: backoff, onStop: onStop
                )
            case .other:
                continue
            case .error(let error):
                child.stop()
                let code: ProtocolError.Code = error.code == .notFound ? .notFound : .internalError
                throw ProtocolError(code: code, message: error.message.isEmpty ? "xcslot follow failed (\(error.code.rawValue))" : error.message)
            case .delta, .unsupported, .malformed:
                child.stop()
                throw ProtocolError(code: .internalError, message: "xcslot follow's answer was unreadable")
            }
        }
    }

    private init(
        wire: SlotTimelineSnapshot, cursor: String, child: SlotWatchChild, lines: AsyncStream<String>.Iterator, start: @escaping Start,
        clock: any Clock<Duration>, backoff: [Duration], onStop: @escaping @Sendable () -> Void
    ) {
        snapshot = wire
        self.lines = lines
        self.start = start
        self.clock = clock
        self.backoff = backoff
        self.onStop = onStop
        self.cursor = cursor
        ended = wire.ended
        state.withLock { $0.child = child }
        if ended { stop() }
    }

    /// The next delta (or the final `ended` one); nil once ended, stopped, cancelled or given up.
    func next() async -> SlotTimelineDelta? {
        while !ended, !Task.isCancelled, !isStopped {
            guard let line = await lines.next() else {
                guard await restart() else { return nil }
                continue
            }
            switch SlotsFollowLine.decode(line) {
            case .delta(let delta):
                // Only a delta is progress: a child printing nothing usable and dying counts toward `maxRestarts`.
                failures = 0
                cursor = delta.cursor
                if delta.ended == true {
                    ended = true
                    stop()
                }
                var wire = Self.wire(delta)
                wire.jobID = snapshot.jobID
                return wire
            case .error(let error) where error.code == .notFound:
                // Pruned while the follow was being resumed.
                stop()
                return nil
            case .snapshot, .other, .error, .unsupported, .malformed:
                Self.logger.notice("xcslot follow \(self.snapshot.jobID, privacy: .public): skipped a line it can't use")
                continue
            }
        }
        return nil
    }

    /// Stops the stream; a waiting `next()` returns nil. Idempotent.
    func stop() {
        let child = state.withLock { state -> SlotWatchChild?? in
            guard !state.stopped else { return nil }
            state.stopped = true
            defer { state.child = nil }
            return .some(state.child)
        }
        guard let child else { return }
        child?.stop()
        onStop()
    }

    private var isStopped: Bool { state.withLock { $0.stopped } }

    /// A new child after the current one ended early; false when stopped, cancelled or past `maxRestarts`.
    private func restart() async -> Bool {
        let reason = lastFailure ?? state.withLock { $0.child?.ended() } ?? "stopped"
        lastFailure = nil
        guard !isStopped, !Task.isCancelled else { return false }
        // Nothing to resume from (an older or broken xcslot): a restart would re-send records or lose them.
        guard !cursor.isEmpty else {
            Self.logger.error("xcslot follow \(self.snapshot.jobID, privacy: .public) ended (\(reason, privacy: .public)) without a cursor")
            stop()
            return false
        }
        guard failures < Self.maxRestarts else {
            Self.logger.error("xcslot follow \(self.snapshot.jobID, privacy: .public) gave up (\(reason, privacy: .public))")
            stop()
            return false
        }
        let delay = backoff[min(failures, backoff.count - 1)]
        failures += 1
        Self.logger.notice("xcslot follow \(self.snapshot.jobID, privacy: .public) ended (\(reason, privacy: .public)); resuming")
        do { try await clock.sleep(for: delay) } catch { return false }
        guard !isStopped else { return false }
        let child: SlotWatchChild
        do {
            child = try start(cursor)
        } catch {
            lastFailure = "didn't start: \(error)"
            return !isStopped
        }
        let stopped = state.withLock { state in
            if !state.stopped { state.child = child }
            return state.stopped
        }
        if stopped {
            child.stop()
            return false
        }
        lines = child.lines.makeAsyncIterator()
        return true
    }

    // MARK: - Wire

    static func wire(_ snapshot: SlotsTimelineSnapshot) -> SlotTimelineSnapshot {
        SlotTimelineSnapshot(
            jobID: snapshot.jobID, followID: 0, meta: snapshot.meta.map(wire), events: snapshot.events.map(wire),
            samples: snapshot.samples.map(wire), lines: snapshot.lines, ended: snapshot.ended, exit: snapshot.exit, trimmed: snapshot.trimmed
        )
    }

    static func wire(_ delta: SlotsTimelineDelta) -> SlotTimelineDelta {
        SlotTimelineDelta(
            jobID: delta.jobID, followID: 0, events: delta.events.map(wire), samples: delta.samples.map(wire), lines: delta.lines,
            skipped: delta.skipped, ended: delta.ended, exit: delta.exit
        )
    }

    static func wire(_ meta: SlotsTimelineMeta) -> SlotTimelineMeta {
        SlotTimelineMeta(
            pool: meta.pool, seq: meta.seq, pid: meta.pid, label: meta.label, command: meta.command, project: meta.project,
            worktree: meta.worktree, weight: meta.weight, maxRun: meta.maxRun, maxIdle: meta.maxIdle, startedAt: meta.startedAt,
            enqueuedAt: meta.enqueuedAt, parent: meta.parent
        )
    }

    static func wire(_ event: SlotsTimelineEvent) -> SlotTimelineEvent {
        SlotTimelineEvent(
            at: event.at, kind: event.kind, message: event.message, output: event.output, name: event.name, result: event.result,
            suite: event.suite, path: event.path, exit: event.exit, seconds: event.seconds.flatMap { $0.isFinite ? $0 : nil }
        )
    }

    static func wire(_ sample: SlotsTimelineSample) -> SlotTimelineSample {
        SlotTimelineSample(
            at: sample.at, cpuPercent: sample.cpuPercent.isFinite ? sample.cpuPercent : 0, footprintBytes: sample.footprintBytes,
            processes: sample.processes
        )
    }

    static func wire(_ summary: SlotsTimelines.Summary) -> SlotTimelineSummary {
        SlotTimelineSummary(
            jobID: summary.jobID, pool: summary.pool, label: summary.label, command: summary.command, project: summary.project,
            worktree: summary.worktree, parent: summary.parent, enqueuedAt: summary.enqueuedAt, startedAt: summary.startedAt,
            endedAt: summary.endedAt, ended: summary.ended, exit: summary.exit,
            rerun: summary.ended && (summary.exit ?? 0) != 0 ? summary.rerun.map { $0 == .passed ? .passed : .running } : nil, rerunOf: summary.rerunOf
        )
    }
}
