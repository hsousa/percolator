import Darwin
import Foundation
import PercolatorProtocol
import Slots

/// Reads `live/` timelines into wire values (#706, ADR 0013). Read-only; every call blocks on file I/O, so callers run it
/// on `SlotMonitor.io`.
enum SlotTimelineFiles {
    /// Where a follow has read up to.
    struct Cursor: Sendable, Equatable {
        var events: UInt64
        var samples: UInt64
        var output: TimelineReader.OutputPosition
        /// The ending event already read, while records after it are still being read (a capped read).
        var ending: TimelineEvent?
    }

    /// Output lines in a `slots.follow` snapshot.
    static let snapshotLines = 500
    /// Most retained runs `slots.timelines` lists (xcslot keeps ~50 finished plus the live ones).
    static let maxSummaries = 200
    /// Reader calls (each <= `TimelineReader.readLimit` 4 MiB) per file for a snapshot; past it the rest waits for the
    /// next read (`more`).
    static let maxChunksPerRead = 4
    /// Per file per delta: <= 12 MiB raw over three files, under the 16 MiB frame, so a delta is cut to fit (losing records)
    /// only when re-encoding inflates lines (escapes); `more` carries the rest to the next read.
    static let deltaChunksPerRead = 1

    /// The timeline dir of job `<pool>:<seq>` under `live`: a real directory (not a symlink) named `<pool>-<seq>-<pid>`;
    /// several (a reset store reusing a seq) -> the most recently written. Nil when none.
    static func find(live: URL, pool: String, seq: UInt64) -> URL? {
        let matches = timelineDirs(live).filter { $0.pool == pool && $0.seq == seq }
        return matches.max { modified($0.url) < modified($1.url) }?.url
    }

    /// Everything so far and where it ends. Liveness is read BEFORE the events: an exit written right before the writer
    /// lets go of its lock is then always seen (else a fresh exit could read as "ended without exit"). Ended only once
    /// nothing is left unread (`more`: a read stopped at its cap; the follow reads on at once).
    static func snapshot(_ dir: URL, jobID: String) -> (snapshot: SlotTimelineSnapshot, cursor: Cursor, more: Bool) {
        let reader = TimelineReader(dir: dir)
        let alive = reader.holderAlive()
        let events = readAll(from: 0, chunks: maxChunksPerRead) { reader.events(from: $0) }
        let samples = readAll(from: 0, chunks: maxChunksPerRead) { reader.samples(from: $0) }
        let tail = reader.outputTail(lines: snapshotLines)
        let ending = ending(in: events.items)
        let more = events.more || samples.more
        let ended = !more && (ending != nil || !alive)
        let snapshot = SlotTimelineSnapshot(
            jobID: jobID, followID: 0, meta: reader.meta().map(wire), events: events.items.map(wire), samples: samples.items.map(wire),
            lines: tail.lines, ended: ended, exit: ended ? exitStatus(ending) : nil
        )
        return (snapshot, Cursor(events: events.next, samples: samples.next, output: tail.position, ending: ending), more)
    }

    /// What was written after `cursor`. `more`: a read stopped at its cap (read again soon). `ended`: as in `snapshot`
    /// (an ending event read by an earlier capped read counts, via `cursor.ending`).
    static func delta(
        _ dir: URL, jobID: String, after cursor: Cursor, chunks: Int = deltaChunksPerRead
    ) -> (delta: SlotTimelineDelta, cursor: Cursor, more: Bool) {
        let reader = TimelineReader(dir: dir)
        let alive = reader.holderAlive()
        let events = readAll(from: cursor.events, chunks: chunks) { reader.events(from: $0) }
        let samples = readAll(from: cursor.samples, chunks: chunks) { reader.samples(from: $0) }
        var position = cursor.output, lines: [String] = [], skipped = false, outputMore = true
        for _ in 0..<chunks {
            let read = reader.output(after: position)
            lines += read.lines
            skipped = skipped || read.skipped
            // `output(after:)` reads every newer segment; only the last one read can have stopped at the cap.
            let start = read.position.segment == position.segment ? position.offset : 0
            position = read.position
            if read.position.offset < start || read.position.offset - start < capped {
                outputMore = false
                break
            }
        }
        let ending = ending(in: events.items) ?? cursor.ending
        let more = events.more || samples.more || outputMore
        let ended = !more && (ending != nil || !alive)
        let delta = SlotTimelineDelta(
            jobID: jobID, followID: 0, events: events.items.map(wire), samples: samples.items.map(wire), lines: lines,
            skipped: skipped ? true : nil, ended: ended ? true : nil, exit: ended ? exitStatus(ending) : nil
        )
        return (delta, Cursor(events: events.next, samples: samples.next, output: position, ending: ending), more)
    }

    /// The newest `limit` retained timelines (by enqueue time, else start, else last write; ties: higher seq first),
    /// `sessionID` unset. Only the `limit` most recently modified dirs are read.
    static func summaries(live: URL, limit: Int = maxSummaries) -> [SlotTimelineSummary] {
        let dirs = timelineDirs(live).map { ($0, modified($0.url)) }.sorted { $0.1 > $1.1 }.prefix(limit)
        let read: [(summary: SlotTimelineSummary, seq: UInt64, key: Date)] = dirs.map { entry, modified in
            let reader = TimelineReader(dir: entry.url)
            let alive = reader.holderAlive()
            let meta = reader.meta()
            let ending = reader.ending()
            let ended = ending != nil || !alive
            let summary = SlotTimelineSummary(
                jobID: SlotSessionMapper.jobID(pool: entry.pool, seq: entry.seq), pool: entry.pool, label: meta?.label ?? "",
                command: meta?.command ?? "", project: meta?.project ?? "", worktree: meta?.worktree ?? "", parent: meta?.parent,
                enqueuedAt: meta?.enqueuedAt, startedAt: meta?.startedAt, endedAt: ending?.at ?? (ended ? reader.lastWrite() ?? modified : nil),
                ended: ended, exit: exitStatus(ending)
            )
            return (summary, entry.seq, meta?.enqueuedAt ?? meta?.startedAt ?? modified)
        }
        return read.sorted { ($0.key, $0.seq, $1.summary.jobID) > ($1.key, $1.seq, $0.summary.jobID) }.map(\.summary)
    }

    // MARK: - Reading

    private static func timelineDirs(_ live: URL) -> [(url: URL, pool: String, seq: UInt64)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: live.path)) ?? []
        return names.compactMap { name in
            guard !name.hasPrefix("."), let parsed = Timeline.parseDirectoryName(name) else { return nil }
            let url = live.appending(path: name, directoryHint: .isDirectory)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            return (url, parsed.pool, parsed.seq)
        }
    }

    private static func modified(_ url: URL) -> Date {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .distantPast }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
    }

    private static func readAll<Item: Sendable>(
        from offset: UInt64, chunks: Int, _ read: (UInt64) -> TimelineReader.Chunk<Item>
    ) -> (items: [Item], next: UInt64, more: Bool) {
        var items: [Item] = [], next = offset
        for _ in 0..<chunks {
            let chunk = read(next)
            items += chunk.items
            // A file shorter than the offset restarts from 0 (replaced); its records count as new.
            let start = chunk.next < next ? 0 : next
            next = chunk.next
            if chunk.next - start < capped { return (items, next, false) }
        }
        return (items, next, true)
    }

    /// A read that consumed at least this stopped at `TimelineReader.readLimit` (less: it reached the end; a torn or
    /// oversized last line is at most `maxRecordBytes`): more may follow.
    private static let capped = UInt64(TimelineReader.readLimit - TimelineReader.maxRecordBytes)

    private static func ending(in events: [TimelineEvent]) -> TimelineEvent? {
        events.last { Timeline.endingKinds.contains($0.kind) }
    }

    private static func exitStatus(_ ending: TimelineEvent?) -> Int32? {
        ending?.kind == .exit ? ending?.exit : nil
    }

    // MARK: - Wire

    static func wire(_ meta: TimelineMeta) -> SlotTimelineMeta {
        SlotTimelineMeta(
            pool: meta.pool, seq: meta.seq, pid: meta.pid, label: meta.label, command: meta.command, project: meta.project,
            worktree: meta.worktree, weight: meta.weight, maxRun: meta.maxRun, maxIdle: meta.maxIdle, startedAt: meta.startedAt,
            enqueuedAt: meta.enqueuedAt, parent: meta.parent
        )
    }

    static func wire(_ event: TimelineEvent) -> SlotTimelineEvent {
        SlotTimelineEvent(
            at: event.at, kind: event.kind.rawValue, message: event.message, output: event.output?.rawValue, name: event.name,
            result: event.result?.rawValue, suite: event.suite, path: event.path, exit: event.exit,
            seconds: event.seconds.flatMap { $0.isFinite ? $0 : nil }
        )
    }

    static func wire(_ sample: TimelineSample) -> SlotTimelineSample {
        // A non-finite number can't be encoded: one hostile record must not fail the whole frame.
        SlotTimelineSample(at: sample.at, cpuPercent: sample.cpuPercent.isFinite ? sample.cpuPercent : 0, footprintBytes: sample.footprintBytes, processes: sample.processes)
    }
}
