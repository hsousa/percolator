import Foundation

// A job's xcslot timeline (ADR 0013): `slots.follow` / `slots.unfollow` / `slots.timelines`. Added in 99 (#706).
// Wire copies of the store's `live/` records (`Slots.TimelineMeta`, `TimelineEvent`, `TimelineSample`; Protocol can't
// import Slots). Decode tolerant: only ids and timestamps are required; a wrong-typed optional field is nil, an
// undecodable list entry is dropped.

/// `slots.follow` / `slots.unfollow`.
public struct SlotFollowParams: Codable, Hashable, Sendable {
    /// `<pool>:<seq>`.
    public var jobID: String

    public init(jobID: String) { self.jobID = jobID }
}

/// What the run is (`meta.json`).
public struct SlotTimelineMeta: Codable, Hashable, Sendable {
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
    /// Set on a merge queue's run, whose worktree is no session's (240, #1609): names the session being landed when it began.
    public var mergeQueue: SlotMergeQueueCheck?

    public init(
        pool: String, seq: UInt64, pid: Int32, label: String = "", command: String = "", project: String = "", worktree: String = "",
        weight: Int = 1, maxRun: Int? = nil, maxIdle: Int? = nil, startedAt: Date? = nil, enqueuedAt: Date? = nil, parent: String? = nil,
        mergeQueue: SlotMergeQueueCheck? = nil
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
        self.mergeQueue = mergeQueue
    }

    enum CodingKeys: String, CodingKey {
        case pool, seq, pid, label, command, project, worktree, weight, maxRun, maxIdle, startedAt, enqueuedAt, parent, mergeQueue
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pool = try c.decode(String.self, forKey: .pool)
        seq = try c.decode(UInt64.self, forKey: .seq)
        pid = try c.decode(Int32.self, forKey: .pid)
        label = c.tolerant(.label) ?? ""
        command = c.tolerant(.command) ?? ""
        project = c.tolerant(.project) ?? ""
        worktree = c.tolerant(.worktree) ?? ""
        weight = c.tolerant(.weight) ?? 1
        maxRun = c.tolerant(.maxRun)
        maxIdle = c.tolerant(.maxIdle)
        startedAt = c.tolerant(.startedAt)
        enqueuedAt = c.tolerant(.enqueuedAt)
        parent = c.tolerant(.parent)
        mergeQueue = c.tolerant(.mergeQueue)
    }
}

/// One `events.jsonl` record. `kind` is open: queued, wait, admitted, yielded, gaveUp, test, timeLimit, stall, hang,
/// truncated, unqueued, exit, or a newer writer's kind (keep, show generically).
public struct SlotTimelineEvent: Codable, Hashable, Sendable {
    public var at: Date
    public var kind: String
    public var message: String?
    /// `admitted`: `captured` or `notCaptured`.
    public var output: String?
    /// `test`: the test or suite name.
    public var name: String?
    /// `test`: started, passed, failed, skipped (open).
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

    enum CodingKeys: String, CodingKey {
        case at, kind, message, output, name, result, suite, path, exit, seconds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decode(Date.self, forKey: .at)
        kind = try c.decode(String.self, forKey: .kind)
        message = c.tolerant(.message)
        output = c.tolerant(.output)
        name = c.tolerant(.name)
        result = c.tolerant(.result)
        suite = c.tolerant(.suite)
        path = c.tolerant(.path)
        exit = c.tolerant(.exit)
        seconds = c.tolerant(.seconds)
    }
}

/// One `samples.jsonl` record: the job's process tree at `at`.
public struct SlotTimelineSample: Codable, Hashable, Sendable {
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

    enum CodingKeys: String, CodingKey {
        case at, cpuPercent, footprintBytes, processes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decode(Date.self, forKey: .at)
        cpuPercent = c.tolerant(.cpuPercent) ?? 0
        footprintBytes = c.tolerant(.footprintBytes) ?? 0
        processes = c.tolerant(.processes) ?? 0
    }
}

/// `slots.follow`'s answer: the timeline so far. Deltas for it follow as `slots.timeline` envelopes with the same
/// `followID` (daemon-assigned per follow, so a client can tell a replaced follow's late deltas apart).
public struct SlotTimelineSnapshot: Codable, Hashable, Sendable {
    public var jobID: String
    public var followID: UInt64
    /// Nil when `meta.json` is missing or unreadable.
    public var meta: SlotTimelineMeta?
    public var events: [SlotTimelineEvent]
    public var samples: [SlotTimelineSample]
    /// The last output lines (at most 500), oldest first. Empty when output isn't captured.
    public var lines: [String]
    /// An `exit`/`yielded`/`unqueued` event, or the writer gone without one.
    public var ended: Bool
    /// The `exit` event's status; nil while running or when the run ended without one.
    public var exit: Int32?
    /// The oldest samples, events or lines were cut to fit a frame (omitted when false).
    public var trimmed: Bool?

    public init(
        jobID: String, followID: UInt64, meta: SlotTimelineMeta?, events: [SlotTimelineEvent], samples: [SlotTimelineSample], lines: [String],
        ended: Bool, exit: Int32? = nil, trimmed: Bool? = nil
    ) {
        self.jobID = jobID
        self.followID = followID
        self.meta = meta
        self.events = events
        self.samples = samples
        self.lines = lines
        self.ended = ended
        self.exit = exit
        self.trimmed = trimmed
    }

    enum CodingKeys: String, CodingKey {
        case jobID, followID, meta, events, samples, lines, ended, exit, trimmed
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try c.decode(String.self, forKey: .jobID)
        followID = try c.decode(UInt64.self, forKey: .followID)
        meta = c.tolerant(.meta)
        events = c.decodeLossyList(SlotTimelineEvent.self, forKey: .events) ?? []
        samples = c.decodeLossyList(SlotTimelineSample.self, forKey: .samples) ?? []
        lines = c.decodeLossyList(String.self, forKey: .lines) ?? []
        ended = c.tolerant(.ended) ?? false
        exit = c.tolerant(.exit)
        trimmed = c.tolerant(.trimmed)
    }
}

/// What a followed timeline gained since the last snapshot or delta (`slots.timeline` envelope), batched <= 4/s.
public struct SlotTimelineDelta: Codable, Hashable, Sendable {
    public var jobID: String
    public var followID: UInt64
    public var events: [SlotTimelineEvent]
    public var samples: [SlotTimelineSample]
    public var lines: [String]
    /// Output lines were lost before `lines` (a segment rotated away, or the delta was cut to fit a frame).
    public var skipped: Bool?
    /// The run ended (sent once; nothing follows for this follow).
    public var ended: Bool?
    public var exit: Int32?

    public init(
        jobID: String, followID: UInt64, events: [SlotTimelineEvent] = [], samples: [SlotTimelineSample] = [], lines: [String] = [],
        skipped: Bool? = nil, ended: Bool? = nil, exit: Int32? = nil
    ) {
        self.jobID = jobID
        self.followID = followID
        self.events = events
        self.samples = samples
        self.lines = lines
        self.skipped = skipped
        self.ended = ended
        self.exit = exit
    }

    enum CodingKeys: String, CodingKey {
        case jobID, followID, events, samples, lines, skipped, ended, exit
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try c.decode(String.self, forKey: .jobID)
        followID = try c.decode(UInt64.self, forKey: .followID)
        events = c.decodeLossyList(SlotTimelineEvent.self, forKey: .events) ?? []
        samples = c.decodeLossyList(SlotTimelineSample.self, forKey: .samples) ?? []
        lines = c.decodeLossyList(String.self, forKey: .lines) ?? []
        skipped = c.tolerant(.skipped)
        ended = c.tolerant(.ended)
        exit = c.tolerant(.exit)
    }
}

/// What became of a failed run whose failed test suites run once more (244, #1615).
public enum SlotRerun: String, Codable, Hashable, Sendable, CaseIterable {
    /// The second run waits, runs, or ended and isn't judged yet.
    case running
    /// It showed every failed test passing: a flake.
    case passed
}

/// One retained run in `slots.timelines`' answer (newest first).
public struct SlotTimelineSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String { jobID }
    public var jobID: String
    public var pool: String
    public var label: String
    public var command: String
    public var project: String
    public var worktree: String
    public var sessionID: SessionID?
    public var parent: String?
    public var enqueuedAt: Date?
    public var startedAt: Date?
    /// The exit event's time, else (ended without one) the last write.
    public var endedAt: Date?
    public var ended: Bool
    public var exit: Int32?
    /// Set on a merge queue's run, whose worktree is no session's (240, #1609): names the session being landed when it began.
    public var mergeQueue: SlotMergeQueueCheck?
    /// Only on a failed run whose failed tests run again (244, #1615); nil too when that failed or proved nothing.
    public var rerun: SlotRerun?
    /// The run whose failed tests this one runs again (`jobID`).
    public var rerunOf: String?

    public init(
        jobID: String, pool: String, label: String = "", command: String = "", project: String = "", worktree: String = "",
        sessionID: SessionID? = nil, parent: String? = nil, enqueuedAt: Date? = nil, startedAt: Date? = nil, endedAt: Date? = nil,
        ended: Bool, exit: Int32? = nil, mergeQueue: SlotMergeQueueCheck? = nil, rerun: SlotRerun? = nil, rerunOf: String? = nil
    ) {
        self.jobID = jobID
        self.pool = pool
        self.label = label
        self.command = command
        self.project = project
        self.worktree = worktree
        self.sessionID = sessionID
        self.parent = parent
        self.enqueuedAt = enqueuedAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.ended = ended
        self.exit = exit
        self.mergeQueue = mergeQueue
        self.rerun = rerun
        self.rerunOf = rerunOf
    }

    enum CodingKeys: String, CodingKey {
        case jobID, pool, label, command, project, worktree, sessionID, parent, enqueuedAt, startedAt, endedAt, ended, exit, mergeQueue, rerun, rerunOf
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try c.decode(String.self, forKey: .jobID)
        pool = c.tolerant(.pool) ?? ""
        label = c.tolerant(.label) ?? ""
        command = c.tolerant(.command) ?? ""
        project = c.tolerant(.project) ?? ""
        worktree = c.tolerant(.worktree) ?? ""
        sessionID = c.tolerant(.sessionID)
        parent = c.tolerant(.parent)
        enqueuedAt = c.tolerant(.enqueuedAt)
        startedAt = c.tolerant(.startedAt)
        endedAt = c.tolerant(.endedAt)
        ended = c.tolerant(.ended) ?? false
        exit = c.tolerant(.exit)
        mergeQueue = c.tolerant(.mergeQueue)
        rerun = c.tolerant(.rerun)
        rerunOf = c.tolerant(.rerunOf)
    }
}

extension KeyedDecodingContainer {
    /// The value at `key`, nil when missing, null or of the wrong type.
    fileprivate func tolerant<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}
