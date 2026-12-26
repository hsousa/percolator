import Foundation

// `xcslot follow <pool>:<seq> --json` and `xcslot timelines --json` (ADR 0030, #1059): a job's timeline (ADR 0013) as
// xcslot reads it. Same `api: 1` rules as `SlotsAPI`: fields and kinds only added, decoded leniently.

/// What the run is (`meta.json`).
public struct SlotsTimelineMeta: Codable, Sendable, Equatable {
    public var pool: String
    public var seq: UInt64
    public var pid: Int32
    public var label: String
    public var command: String
    public var project: String
    public var worktree: String
    public var weight: Int
    public var maxRun: Int?
    public var maxIdle: Int?
    public var startedAt: Date?
    public var enqueuedAt: Date?
    /// The enclosing run's timeline id (`<pool>-<seq>-<pid>`), when nested.
    public var parent: String?
    public var cold: Bool?

    public init(
        pool: String, seq: UInt64, pid: Int32, label: String = "", command: String = "", project: String = "", worktree: String = "",
        weight: Int = 1, maxRun: Int? = nil, maxIdle: Int? = nil, startedAt: Date? = nil, enqueuedAt: Date? = nil, parent: String? = nil,
        cold: Bool? = nil
    ) {
        self.pool = pool
        self.seq = seq
        self.pid = pid
        self.label = label
        self.command = command
        self.project = project
        self.worktree = worktree
        self.weight = weight
        self.maxRun = maxRun
        self.maxIdle = maxIdle
        self.startedAt = startedAt
        self.enqueuedAt = enqueuedAt
        self.parent = parent
        self.cold = cold
    }

    enum CodingKeys: String, CodingKey {
        case pool, seq, pid, label, command, project, worktree, weight, maxRun, maxIdle, startedAt, enqueuedAt, parent, cold
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pool = try c.decode(String.self, forKey: .pool)
        seq = try c.decode(UInt64.self, forKey: .seq)
        pid = try c.decode(Int32.self, forKey: .pid)
        label = c.lenient(.label) ?? ""
        command = c.lenient(.command) ?? ""
        project = c.lenient(.project) ?? ""
        worktree = c.lenient(.worktree) ?? ""
        weight = max(1, c.lenient(.weight) ?? 1)
        maxRun = c.lenient(.maxRun)
        maxIdle = c.lenient(.maxIdle)
        startedAt = c.lenient(.startedAt)
        enqueuedAt = c.lenient(.enqueuedAt)
        parent = c.lenient(.parent)
        cold = c.lenient(.cold)
    }
}

/// One `events.jsonl` record. `kind` is open (queued, wait, admitted, yielded, gaveUp, test, timeLimit, stall, hang,
/// truncated, unqueued, exit, or a newer one); so are `output` and `result`.
public struct SlotsTimelineEvent: Codable, Sendable, Equatable {
    public var at: Date
    public var kind: String
    public var message: String?
    public var output: String?
    public var name: String?
    public var result: String?
    public var suite: Bool?
    public var path: String?
    public var exit: Int32?
    public var seconds: Double?

    public init(
        at: Date, kind: String, message: String? = nil, output: String? = nil, name: String? = nil, result: String? = nil,
        suite: Bool? = nil, path: String? = nil, exit: Int32? = nil, seconds: Double? = nil
    ) {
        self.at = at
        self.kind = kind
        self.message = message
        self.output = output
        self.name = name
        self.result = result
        self.suite = suite
        self.path = path
        self.exit = exit
        self.seconds = seconds
    }

    enum CodingKeys: String, CodingKey { case at, kind, message, output, name, result, suite, path, exit, seconds }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decode(Date.self, forKey: .at)
        kind = try c.decode(String.self, forKey: .kind)
        message = c.lenient(.message)
        output = c.lenient(.output)
        name = c.lenient(.name)
        result = c.lenient(.result)
        suite = c.lenient(.suite)
        path = c.lenient(.path)
        exit = c.lenient(.exit)
        seconds = c.lenient(.seconds)
    }
}

/// One `samples.jsonl` record: the job's process tree at `at`.
public struct SlotsTimelineSample: Codable, Sendable, Equatable {
    public var at: Date
    /// Percent of one core (400 = four cores busy).
    public var cpuPercent: Double
    public var footprintBytes: UInt64
    public var processes: Int

    public init(at: Date, cpuPercent: Double, footprintBytes: UInt64, processes: Int) {
        self.at = at
        self.cpuPercent = cpuPercent
        self.footprintBytes = footprintBytes
        self.processes = processes
    }

    enum CodingKeys: String, CodingKey { case at, cpuPercent, footprintBytes, processes }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decode(Date.self, forKey: .at)
        cpuPercent = c.lenient(.cpuPercent) ?? 0
        footprintBytes = c.lenient(.footprintBytes) ?? 0
        processes = c.lenient(.processes) ?? 0
    }
}

/// `follow`'s first line (`kind` `snapshot`): the timeline so far. `cursor` (opaque) resumes after it: `follow --after`.
public struct SlotsTimelineSnapshot: Codable, Sendable, Equatable {
    public static let kind = "snapshot"

    public var api: Int
    public var jobID: String
    /// Nil when `meta.json` is missing or unreadable.
    public var meta: SlotsTimelineMeta?
    public var events: [SlotsTimelineEvent]
    public var samples: [SlotsTimelineSample]
    /// The last output lines (at most 500), oldest first.
    public var lines: [String]
    /// An `exit`/`yielded`/`unqueued` event, or the writer gone without one; nothing follows.
    public var ended: Bool
    /// The `exit` event's status; nil while running or when the run ended without one.
    public var exit: Int32?
    public var cursor: String
    /// The oldest samples, events or lines were cut to keep the line under xcslot's cap (omitted when false).
    public var trimmed: Bool?

    public init(
        api: Int = SlotsAPI.current, jobID: String, meta: SlotsTimelineMeta?, events: [SlotsTimelineEvent], samples: [SlotsTimelineSample],
        lines: [String], ended: Bool, exit: Int32? = nil, cursor: String, trimmed: Bool? = nil
    ) {
        self.api = api
        self.jobID = jobID
        self.meta = meta
        self.events = events
        self.samples = samples
        self.lines = lines
        self.ended = ended
        self.exit = exit
        self.cursor = cursor
        self.trimmed = trimmed
    }

    enum CodingKeys: String, CodingKey { case api, kind, jobID, meta, events, samples, lines, ended, exit, cursor, trimmed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        jobID = try c.decode(String.self, forKey: .jobID)
        meta = c.lenient(.meta)
        events = c.lossy(.events)
        samples = c.lossy(.samples)
        lines = c.lossy(.lines)
        ended = c.lenient(.ended) ?? false
        exit = c.lenient(.exit)
        cursor = c.lenient(.cursor) ?? ""
        trimmed = c.lenient(.trimmed)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(jobID, forKey: .jobID)
        try c.encodeIfPresent(meta, forKey: .meta)
        try c.encode(events, forKey: .events)
        try c.encode(samples, forKey: .samples)
        try c.encode(lines, forKey: .lines)
        try c.encode(ended, forKey: .ended)
        try c.encodeIfPresent(exit, forKey: .exit)
        try c.encode(cursor, forKey: .cursor)
        try c.encodeIfPresent(trimmed, forKey: .trimmed)
    }
}

/// Every later `follow` line (`kind` `delta`): what was written since the previous line, at most 4 per second. The one
/// carrying `ended` is the last; the command exits 0 after it.
public struct SlotsTimelineDelta: Codable, Sendable, Equatable {
    public static let kind = "delta"

    public var api: Int
    public var jobID: String
    public var events: [SlotsTimelineEvent]
    public var samples: [SlotsTimelineSample]
    public var lines: [String]
    /// Output lines were lost before `lines` (their segment rotated away unread).
    public var skipped: Bool?
    public var ended: Bool?
    public var exit: Int32?
    public var cursor: String

    public init(
        api: Int = SlotsAPI.current, jobID: String, events: [SlotsTimelineEvent] = [], samples: [SlotsTimelineSample] = [],
        lines: [String] = [], skipped: Bool? = nil, ended: Bool? = nil, exit: Int32? = nil, cursor: String
    ) {
        self.api = api
        self.jobID = jobID
        self.events = events
        self.samples = samples
        self.lines = lines
        self.skipped = skipped
        self.ended = ended
        self.exit = exit
        self.cursor = cursor
    }

    /// Nothing to send (no records, no loss, not the end).
    public var isEmpty: Bool { events.isEmpty && samples.isEmpty && lines.isEmpty && skipped != true && ended != true }

    enum CodingKeys: String, CodingKey { case api, kind, jobID, events, samples, lines, skipped, ended, exit, cursor }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        jobID = try c.decode(String.self, forKey: .jobID)
        events = c.lossy(.events)
        samples = c.lossy(.samples)
        lines = c.lossy(.lines)
        skipped = c.lenient(.skipped)
        ended = c.lenient(.ended)
        exit = c.lenient(.exit)
        cursor = c.lenient(.cursor) ?? ""
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(jobID, forKey: .jobID)
        try c.encode(events, forKey: .events)
        try c.encode(samples, forKey: .samples)
        try c.encode(lines, forKey: .lines)
        try c.encodeIfPresent(skipped, forKey: .skipped)
        try c.encodeIfPresent(ended, forKey: .ended)
        try c.encodeIfPresent(exit, forKey: .exit)
        try c.encode(cursor, forKey: .cursor)
    }
}

/// `xcslot timelines --json` (`kind` `timelines`): the retained runs, newest first.
public struct SlotsTimelines: Codable, Sendable, Equatable {
    public static let kind = "timelines"

    public var api: Int
    public var timelines: [Summary]

    public init(api: Int = SlotsAPI.current, timelines: [Summary]) {
        self.api = api
        self.timelines = timelines
    }

    enum CodingKeys: String, CodingKey { case api, kind, timelines }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        timelines = c.lossy(.timelines)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(timelines, forKey: .timelines)
    }

    public enum Rerun: String, Codable, Sendable {
        /// It waits (for its turn or a simulator), runs or is being judged.
        case running
        /// It showed every failed test passing.
        case passed
    }

    public struct Summary: Codable, Sendable, Equatable {
        /// `<pool>:<seq>`.
        public var jobID: String
        public var pool: String
        public var label: String
        public var command: String
        public var project: String
        public var worktree: String
        public var parent: String?
        public var enqueuedAt: Date?
        public var startedAt: Date?
        /// The exit event's time, else (ended without one) the last write.
        public var endedAt: Date?
        public var ended: Bool
        public var exit: Int32?
        /// On a run that failed: what the second run of its failed tests does or did (#1615).
        public var rerun: Rerun?
        /// The run (`<pool>:<seq>`) whose failed test suites this one runs again.
        public var rerunOf: String?

        public init(
            jobID: String, pool: String, label: String = "", command: String = "", project: String = "", worktree: String = "",
            parent: String? = nil, enqueuedAt: Date? = nil, startedAt: Date? = nil, endedAt: Date? = nil, ended: Bool, exit: Int32? = nil,
            rerun: Rerun? = nil, rerunOf: String? = nil
        ) {
            self.jobID = jobID
            self.pool = pool
            self.label = label
            self.command = command
            self.project = project
            self.worktree = worktree
            self.parent = parent
            self.enqueuedAt = enqueuedAt
            self.startedAt = startedAt
            self.endedAt = endedAt
            self.ended = ended
            self.exit = exit
            self.rerun = rerun
            self.rerunOf = rerunOf
        }

        enum CodingKeys: String, CodingKey {
            case jobID, pool, label, command, project, worktree, parent, enqueuedAt, startedAt, endedAt, ended, exit, rerun, rerunOf
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            jobID = try c.decode(String.self, forKey: .jobID)
            pool = c.lenient(.pool) ?? ""
            label = c.lenient(.label) ?? ""
            command = c.lenient(.command) ?? ""
            project = c.lenient(.project) ?? ""
            worktree = c.lenient(.worktree) ?? ""
            parent = c.lenient(.parent)
            enqueuedAt = c.lenient(.enqueuedAt)
            startedAt = c.lenient(.startedAt)
            endedAt = c.lenient(.endedAt)
            ended = c.lenient(.ended) ?? false
            exit = c.lenient(.exit)
            rerun = c.lenient(.rerun)
            rerunOf = c.lenient(.rerunOf)
        }
    }
}

/// One decoded `follow --json` line.
public enum SlotsFollowLine: Sendable, Equatable {
    case snapshot(SlotsTimelineSnapshot)
    case delta(SlotsTimelineDelta)
    /// `kind: error` (`notFound`: no timeline for the job): the only line; exit 1.
    case error(SlotsQueueError)
    /// A kind this client doesn't know (a newer xcslot): skip it.
    case other(kind: String)
    case unsupported(api: Int)
    case malformed

    private struct Header: Decodable {
        var api: Int
        var kind: String?
    }

    public static func decode(_ line: some StringProtocol, api: Int = SlotsAPI.current) -> SlotsFollowLine {
        let data = Data(line.utf8)
        let decoder = SlotsAPI.decoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return .malformed }
        guard header.api == api else { return .unsupported(api: header.api) }
        switch header.kind {
        case SlotsTimelineSnapshot.kind?:
            return (try? decoder.decode(SlotsTimelineSnapshot.self, from: data)).map(SlotsFollowLine.snapshot) ?? .malformed
        case SlotsTimelineDelta.kind?:
            return (try? decoder.decode(SlotsTimelineDelta.self, from: data)).map(SlotsFollowLine.delta) ?? .malformed
        case SlotsQueueError.kind?:
            return (try? decoder.decode(SlotsQueueError.self, from: data)).map(SlotsFollowLine.error) ?? .malformed
        case let kind?: return .other(kind: kind)
        case nil: return .malformed
        }
    }
}

extension KeyedDecodingContainer {
    /// The value at `key`; nil when missing, null or of the wrong type.
    fileprivate func lenient<T: Decodable>(_ key: Key) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }

    /// The list at `key` with undecodable entries dropped; empty when missing or not a list.
    fileprivate func lossy<T: Decodable>(_ key: Key) -> [T] { (try? decodeIfPresent(Lossy<T>.self, forKey: key))?.values ?? [] }
}
