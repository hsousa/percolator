import Darwin
import Foundation
import SlotsClient

/// Where a follow has read up to (ADR 0013, #1059). `text` is `follow`'s opaque `cursor` and what `--after` takes.
public struct TimelineCursor: Sendable, Equatable {
    public var events: UInt64
    public var samples: UInt64
    public var output: TimelineReader.OutputPosition
    /// An ending event already read while records after it were still unread (a capped read).
    public var ending: Ending?

    public struct Ending: Sendable, Equatable {
        /// The `exit` event's status; nil for `yielded`/`unqueued`.
        public var exit: Int32?

        public init(exit: Int32?) { self.exit = exit }
    }

    public static let start = TimelineCursor(events: 0, samples: 0, output: .init(segment: 0, offset: 0), ending: nil)

    public init(events: UInt64, samples: UInt64, output: TimelineReader.OutputPosition, ending: Ending?) {
        self.events = events
        self.samples = samples
        self.output = output
        self.ending = ending
    }

    /// `1.<events>.<samples>.<segment>.<offset>[.e[<exit>]]`.
    public var text: String {
        var text = "1.\(events).\(samples).\(output.segment).\(output.offset)"
        if let ending { text += ".e" + (ending.exit.map(String.init) ?? "") }
        return text
    }

    /// Nil for anything `text` doesn't produce.
    public init?(text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 5 || parts.count == 6, parts[0] == "1",
              parts[1...4].allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }),
              let events = UInt64(parts[1]), let samples = UInt64(parts[2]), let segment = Int(parts[3]), let offset = UInt64(parts[4])
        else { return nil }
        var ending: Ending?
        if parts.count == 6 {
            guard parts[5].hasPrefix("e") else { return nil }
            let exit = parts[5].dropFirst()
            if exit.isEmpty {
                ending = Ending(exit: nil)
            } else {
                guard let status = Int32(exit) else { return nil }
                ending = Ending(exit: status)
            }
        }
        self.init(events: events, samples: samples, output: .init(segment: segment, offset: offset), ending: ending)
    }
}

/// Reads `live/` timelines into `SlotsClient` models (ADR 0013): what `xcslot follow` and `timelines` print. Read-only;
/// every call blocks on file I/O.
public enum TimelineRead {
    /// Output lines in a snapshot.
    public static let snapshotLines = 500
    /// Most retained runs `timelines` lists (xcslot keeps ~50 finished plus the live ones).
    public static let maxSummaries = 200
    /// Reader calls (each <= `TimelineReader.readLimit` 4 MiB) per file for a snapshot; past it the rest waits for the
    /// next read (`more`).
    public static let maxChunksPerRead = 4
    /// Per file per delta: <= 12 MiB raw over three files, so a delta fits the daemon's 16 MiB frame unless re-encoding
    /// inflates lines (escapes); `more` carries the rest to the next read.
    public static let deltaChunksPerRead = 1

    /// The timeline dir of job `<pool>:<seq>` under `live`: a real directory (not a symlink) named `<pool>-<seq>-<pid>`;
    /// several (a reset store reusing a seq) -> the most recently written. Nil when none.
    public static func find(live: URL, pool: String, seq: UInt64) -> URL? {
        let matches = timelineDirs(live).filter { $0.pool == pool && $0.seq == seq }
        return matches.max { modified($0.url) < modified($1.url) }?.url
    }

    /// Everything so far and where it ends. Liveness is read BEFORE the events: an exit written right before the writer
    /// lets go of its lock is then always seen (else a fresh exit could read as "ended without exit"). Ended only once
    /// nothing is left unread (`more`: a read stopped at its cap; the follow reads on at once).
    public static func snapshot(_ dir: URL, jobID: String) -> (snapshot: SlotsTimelineSnapshot, cursor: TimelineCursor, more: Bool) {
        let reader = TimelineReader(dir: dir)
        let alive = reader.holderAlive()
        let events = readAll(from: 0, chunks: maxChunksPerRead) { reader.events(from: $0) }
        let samples = readAll(from: 0, chunks: maxChunksPerRead) { reader.samples(from: $0) }
        let tail = reader.outputTail(lines: snapshotLines)
        let ending = ending(in: events.items)
        let more = events.more || samples.more
        let ended = !more && (ending != nil || !alive)
        let cursor = TimelineCursor(events: events.next, samples: samples.next, output: tail.position, ending: ending)
        let snapshot = SlotsTimelineSnapshot(
            jobID: jobID, meta: reader.meta().map(model), events: events.items.map(model), samples: samples.items.map(model),
            lines: tail.lines, ended: ended, exit: ended ? ending?.exit : nil, cursor: cursor.text
        )
        return (snapshot, cursor, more)
    }

    /// What was written after `cursor`. `more`: a read stopped at its cap (read again soon). `ended`: as in `snapshot`
    /// (an ending event read by an earlier capped read counts, via `cursor.ending`).
    public static func delta(
        _ dir: URL, jobID: String, after cursor: TimelineCursor, chunks: Int = deltaChunksPerRead
    ) -> (delta: SlotsTimelineDelta, cursor: TimelineCursor, more: Bool) {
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
        let next = TimelineCursor(events: events.next, samples: samples.next, output: position, ending: ending)
        let delta = SlotsTimelineDelta(
            jobID: jobID, events: events.items.map(model), samples: samples.items.map(model), lines: lines,
            skipped: skipped ? true : nil, ended: ended ? true : nil, exit: ended ? ending?.exit : nil, cursor: next.text
        )
        return (delta, next, more)
    }

    /// The newest `limit` retained timelines (by enqueue time, else start, else last write; ties: higher seq first).
    /// Only the `limit` most recently modified dirs are read.
    public static func summaries(live: URL, limit: Int = maxSummaries) -> [SlotsTimelines.Summary] {
        let dirs = timelineDirs(live).map { ($0, modified($0.url)) }.sorted { $0.1 > $1.1 }.prefix(limit)
        let read: [(summary: SlotsTimelines.Summary, seq: UInt64, key: Date)] = dirs.map { entry, modified in
            let reader = TimelineReader(dir: entry.url)
            let alive = reader.holderAlive()
            let meta = reader.meta()
            let ending = reader.ending()
            let ended = ending != nil || !alive
            let summary = SlotsTimelines.Summary(
                jobID: "\(entry.pool):\(entry.seq)", pool: entry.pool, label: meta?.label ?? "", command: meta?.command ?? "",
                project: meta?.project ?? "", worktree: meta?.worktree ?? "", parent: meta?.parent, enqueuedAt: meta?.enqueuedAt,
                startedAt: meta?.startedAt, endedAt: ending?.at ?? (ended ? reader.lastWrite() ?? modified : nil), ended: ended,
                exit: ending?.kind == .exit ? ending?.exit : nil, rerun: reader.rerun(), rerunOf: meta?.rerunOf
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

    private static func ending(in events: [TimelineEvent]) -> TimelineCursor.Ending? {
        events.last { Timeline.endingKinds.contains($0.kind) }.map { TimelineCursor.Ending(exit: $0.kind == .exit ? $0.exit : nil) }
    }

    // MARK: - Models

    static func model(_ meta: TimelineMeta) -> SlotsTimelineMeta {
        SlotsTimelineMeta(
            pool: meta.pool, seq: meta.seq, pid: meta.pid, label: meta.label, command: meta.command, project: meta.project,
            worktree: meta.worktree, weight: meta.weight, maxRun: meta.maxRun, maxIdle: meta.maxIdle, startedAt: meta.startedAt,
            enqueuedAt: meta.enqueuedAt, parent: meta.parent, cold: meta.cold
        )
    }

    static func model(_ event: TimelineEvent) -> SlotsTimelineEvent {
        SlotsTimelineEvent(
            at: event.at, kind: event.kind.rawValue, message: event.message, output: event.output?.rawValue, name: event.name,
            result: event.result?.rawValue, suite: event.suite, path: event.path, exit: event.exit,
            seconds: event.seconds.flatMap { $0.isFinite ? $0 : nil }
        )
    }

    static func model(_ sample: TimelineSample) -> SlotsTimelineSample {
        // A non-finite number can't be encoded: one hostile record must not fail the whole line.
        SlotsTimelineSample(
            at: sample.at, cpuPercent: sample.cpuPercent.isFinite ? sample.cpuPercent : 0, footprintBytes: sample.footprintBytes,
            processes: sample.processes
        )
    }
}

/// `follow` lines within a byte cap (#1059): a client's reader drops a longer line whole (`XcslotChild.maxLineBytes`),
/// so xcslot cuts the oldest records itself and says so. Snapshot: oldest samples first, then events, then output lines
/// (`trimmed`). Delta: oldest lines first (`skipped`), then samples, then events. `ended`, `exit`, `cursor` always stay.
public enum TimelineLine {
    /// Half the daemon's 64 MiB line limit: raw reads are far below it; only escaping can inflate a line this far.
    public static let maxBytes = 32 << 20

    public static func line(_ snapshot: SlotsTimelineSnapshot, limit: Int = maxBytes) throws -> String {
        var snapshot = snapshot
        var line = try SlotsAPI.line(snapshot)
        while line.utf8.count > limit {
            if !snapshot.samples.isEmpty {
                snapshot.samples.removeFirst((snapshot.samples.count + 1) / 2)
            } else if !snapshot.events.isEmpty {
                snapshot.events.removeFirst((snapshot.events.count + 1) / 2)
            } else if !snapshot.lines.isEmpty {
                snapshot.lines.removeFirst((snapshot.lines.count + 1) / 2)
            } else {
                break
            }
            snapshot.trimmed = true
            line = try SlotsAPI.line(snapshot)
        }
        return line
    }

    public static func line(_ delta: SlotsTimelineDelta, limit: Int = maxBytes) throws -> String {
        var delta = delta
        var line = try SlotsAPI.line(delta)
        while line.utf8.count > limit {
            if !delta.lines.isEmpty {
                delta.lines.removeFirst((delta.lines.count + 1) / 2)
                delta.skipped = true
            } else if !delta.samples.isEmpty {
                delta.samples.removeFirst((delta.samples.count + 1) / 2)
            } else if !delta.events.isEmpty {
                delta.events.removeFirst((delta.events.count + 1) / 2)
            } else {
                break
            }
            line = try SlotsAPI.line(delta)
        }
        return line
    }
}
