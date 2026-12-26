import Foundation

/// A queued run's timeline (#705, ADR 0013): `<store>/live/<pool>-<seq>-<pid>/` with `meta.json`, `events.jsonl`,
/// `samples.jsonl`, `output.<n>` segments and a `.lock` its writer holds for the whole run. Written only by `xcslot`
/// (`TimelineStore`, `TimelineWriter`); readers (`TimelineReader`, the daemon) never write or prune.
public enum Timeline {
    public static let directory = "live"
    public static let metaFile = "meta.json"
    public static let eventsFile = "events.jsonl"
    public static let samplesFile = "samples.jsonl"
    public static let lockFile = ".lock"
    /// What the second run of a failed run's tests proved (`RerunVerdict`), on the failed run.
    public static let rerunFile = "rerun.json"
    /// Held by the shim from before it starts that second run until it has judged it.
    public static let rerunLockFile = "rerun.lock"
    /// Child env: the run's timeline directory name (a nested run records it as `parent`).
    public static let idVariable = "XCSLOT_TIMELINE_ID"

    public static let segmentBytes = 1024 * 1024
    public static let keptSegments = 2
    /// Test events past this count are dropped (one `truncated` event); lifecycle events are always written.
    public static let maxTestEvents = 20_000
    public static let maxSampleBytes = 8 * 1024 * 1024
    public static let sampleInterval: Double = 2
    public static let flushInterval: Double = 0.25
    /// The final flush reads followed-file backlog until this long after `finish` (#830), then always writes the ending
    /// events; the rest is a `truncated` event.
    public static let finalFlushSeconds: Double = 1
    /// `finish` waits the final flush's deadline plus this (the chunk in progress and the ending write); the exit never
    /// hangs on the timeline.
    public static let finishGrace: Double = 1
    /// Largest `XCSLOT_TIMELINE_FINAL_FLUSH`.
    public static let maxFinalFlushSeconds: Double = 60
    public static let maxAge: TimeInterval = 24 * 3600
    public static let keepFinished = 50
    /// How long creating or pruning waits for `live/.lock` (a stuck holder must never hang a run).
    public static let lockWait: TimeInterval = 2
    /// Events after which nothing more is written for the ticket: `exit`, a yielded device lease (the run re-enqueues
    /// under a new ticket), or the queue failing (the command runs unqueued, no exit follows).
    public static let endingKinds: Set<TimelineEvent.Kind> = [.exit, .yielded, .unqueued]

    public static func directoryName(pool: String, seq: UInt64, pid: Int32) -> String { "\(pool)-\(seq)-\(pid)" }

    /// `<pool>-<seq>-<pid>` (pool names `[a-z0-9-]{1,64}`, so split from the right).
    public static func parseDirectoryName(_ name: String) -> (pool: String, seq: UInt64, pid: Int32)? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 3, let pid = Int32(parts[parts.count - 1]), pid > 0, let seq = UInt64(parts[parts.count - 2]),
              parts[parts.count - 1].allSatisfy(\.isASCII), parts[parts.count - 2].allSatisfy(\.isASCII)
        else { return nil }
        let pool = parts.dropLast(2).joined(separator: "-")
        guard (1...64).contains(pool.count), pool.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" })
        else { return nil }
        return (pool, seq, pid)
    }

    /// `XCSLOT_TIMELINE=0|false|off|no` (any case, trimmed) turns timelines off; anything else (or unset) is on.
    public static func isEnabled(_ environment: [String: String]) -> Bool {
        guard let value = environment["XCSLOT_TIMELINE"] else { return true }
        return !["0", "false", "off", "no"].contains(value.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// `XCSLOT_TIMELINE_SAMPLE` (seconds > 0, test hook), default `sampleInterval`.
    public static func sampleInterval(_ environment: [String: String]) -> Double {
        environment["XCSLOT_TIMELINE_SAMPLE"].flatMap(Double.init).flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? sampleInterval
    }

    /// `XCSLOT_TIMELINE_SEGMENT_BYTES` (> 0, test hook), default `segmentBytes`.
    public static func segmentBytes(_ environment: [String: String]) -> Int {
        environment["XCSLOT_TIMELINE_SEGMENT_BYTES"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } ?? segmentBytes
    }

    /// `XCSLOT_TIMELINE_FINAL_FLUSH` (seconds, 0...`maxFinalFlushSeconds`, test hook), default `finalFlushSeconds`.
    public static func finalFlushSeconds(_ environment: [String: String]) -> Double {
        environment["XCSLOT_TIMELINE_FINAL_FLUSH"].flatMap(Double.init).flatMap { (0...maxFinalFlushSeconds).contains($0) ? $0 : nil }
            ?? finalFlushSeconds
    }

    /// The enclosing run: its timeline id (`XCSLOT_TIMELINE_ID`), else its ticket (`XCSLOT_TICKET`, an older parent).
    public static func parent(_ environment: [String: String]) -> String? {
        for key in [idVariable, "XCSLOT_TICKET"] {
            if let value = environment[key], !value.isEmpty { return value }
        }
        return nil
    }
}

/// `meta.json`: what the run is, written once at enqueue. Tolerant decode: only `pool`, `seq`, `pid` required.
public struct TimelineMeta: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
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
    /// When `xcslot run` began (before device-lease waits or a yielded earlier ticket).
    public var startedAt: Date?
    public var enqueuedAt: Date?
    /// The enclosing run (`Timeline.parent`).
    public var parent: String?
    /// The ticket's `cold` (#751), for a reader to show; nil = unknown or an older writer.
    public var cold: Bool?
    /// The run (`<pool>:<seq>`) whose failed test suites this one runs again (`TestRerun.linkVariable`, #1615).
    public var rerunOf: String?

    public init(
        formatVersion: Int = TimelineMeta.currentFormatVersion, pool: String, seq: UInt64, pid: Int32, label: String, command: String,
        project: String, worktree: String, weight: Int, maxRun: Int?, maxIdle: Int?, startedAt: Date?, enqueuedAt: Date?, parent: String?,
        cold: Bool? = nil, rerunOf: String? = nil
    ) {
        self.formatVersion = formatVersion
        self.pool = pool
        self.seq = seq
        self.pid = pid
        self.label = label
        self.command = command
        self.project = project
        self.worktree = worktree
        self.weight = max(1, weight)
        self.maxRun = maxRun
        self.maxIdle = maxIdle
        self.startedAt = startedAt
        self.enqueuedAt = enqueuedAt
        self.parent = parent
        self.cold = cold
        self.rerunOf = rerunOf
    }

    public init(ticket: Ticket, startedAt: Date?, parent: String?, rerunOf: String? = nil) {
        self.init(
            pool: ticket.pool, seq: ticket.seq, pid: ticket.pid, label: ticket.label, command: ticket.command, project: ticket.project,
            worktree: ticket.worktree, weight: ticket.weight, maxRun: ticket.maxRun, maxIdle: ticket.maxIdle, startedAt: startedAt,
            enqueuedAt: ticket.enqueuedAt, parent: parent, cold: ticket.cold, rerunOf: rerunOf
        )
    }

    enum CodingKeys: String, CodingKey {
        case formatVersion, pool, seq, pid, label, command, project, worktree, weight, maxRun, maxIdle, startedAt, enqueuedAt, parent, cold, rerunOf
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pool = try c.decode(String.self, forKey: .pool)
        seq = try c.decode(UInt64.self, forKey: .seq)
        pid = try c.decode(Int32.self, forKey: .pid)
        func optional<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
        formatVersion = optional(.formatVersion) ?? Self.currentFormatVersion
        label = optional(.label) ?? ""
        command = optional(.command) ?? ""
        project = optional(.project) ?? ""
        worktree = optional(.worktree) ?? ""
        weight = max(1, optional(.weight) ?? 1)
        maxRun = optional(.maxRun)
        maxIdle = optional(.maxIdle)
        startedAt = optional(.startedAt)
        enqueuedAt = optional(.enqueuedAt)
        parent = optional(.parent)
        cold = optional(.cold)
        rerunOf = optional(.rerunOf)
    }
}

/// `rerun.json` of a failed run (#1615): the shim's verdict on its second run, whose own exit isn't one (it can be 0 without proof).
public struct RerunVerdict: Codable, Sendable, Equatable {
    /// Every failed test was seen to pass.
    public var passed: Bool

    public init(passed: Bool) { self.passed = passed }
}

/// One `events.jsonl` line. `kind` is open (a newer writer's kinds decode and are kept as raw values); `at` and `kind`
/// are required, every other field is optional and defaults to nil on a wrong type.
public struct TimelineEvent: Codable, Sendable, Equatable {
    public struct Kind: RawRepresentable, Codable, Sendable, Hashable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(_ rawValue: String) { self.rawValue = rawValue }

        public static let queued = Kind("queued")
        /// A wait line (`message` = the exact stderr line).
        public static let wait = Kind("wait")
        /// `output`: whether output is captured.
        public static let admitted = Kind("admitted")
        /// The device lease was yielded: this ticket ends, the run re-enqueues under a new one.
        public static let yielded = Kind("yielded")
        /// Exit 75 (`message` = the give-up line).
        public static let gaveUp = Kind("gaveUp")
        /// `name`, `result`, `suite`.
        public static let test = Kind("test")
        /// A `Time limit was exceeded` output line.
        public static let timeLimit = Kind("timeLimit")
        /// `path` = stall report.
        public static let stall = Kind("stall")
        /// `path` = hang report, `message` = verdict.
        public static let hang = Kind("hang")
        /// Test events stopped at `Timeline.maxTestEvents`, or output lines were dropped (`message`).
        public static let truncated = Kind("truncated")
        /// The queue failed while waiting: the command runs unqueued (`message`); no exit event follows.
        public static let unqueued = Kind("unqueued")
        /// `exit` = xcslot's status, `seconds` = run time since admission (0 if never admitted).
        public static let exit = Kind("exit")
    }

    public enum Output: String, Codable, Sendable {
        case captured, notCaptured
    }

    public var at: Date
    public var kind: Kind
    public var message: String?
    public var output: Output?
    public var name: String?
    public var result: TestProgress.Result?
    public var suite: Bool?
    public var path: String?
    public var exit: Int32?
    public var seconds: Double?

    public init(
        at: Date, kind: Kind, message: String? = nil, output: Output? = nil, name: String? = nil, result: TestProgress.Result? = nil,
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

    /// A test event for `transition` (suite only set for suites).
    public init(at: Date, test transition: TestProgress.Transition) {
        self.init(at: at, kind: .test, name: transition.name, result: transition.result, suite: transition.kind == .suite ? true : nil)
    }

    enum CodingKeys: String, CodingKey {
        case at, kind, message, output, name, result, suite, path, exit, seconds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decode(Date.self, forKey: .at)
        kind = Kind(try c.decode(String.self, forKey: .kind))
        func optional<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
        message = optional(.message)
        output = optional(.output)
        name = optional(.name)
        result = optional(.result)
        suite = optional(.suite)
        path = optional(.path)
        exit = optional(.exit)
        seconds = optional(.seconds)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(at, forKey: .at)
        try c.encode(kind.rawValue, forKey: .kind)
        try c.encodeIfPresent(message, forKey: .message)
        try c.encodeIfPresent(output, forKey: .output)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(result, forKey: .result)
        try c.encodeIfPresent(suite, forKey: .suite)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encodeIfPresent(exit, forKey: .exit)
        try c.encodeIfPresent(seconds, forKey: .seconds)
    }
}

/// One `samples.jsonl` line: the job's process tree at `at`. Only `at` required.
public struct TimelineSample: Codable, Sendable, Equatable {
    public var at: Date
    /// Tree CPU since the previous sample, percent of one core (400 = four cores busy).
    public var cpuPercent: Double
    /// Summed `ri_phys_footprint` of the tree.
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
        func optional<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
        cpuPercent = optional(.cpuPercent) ?? 0
        footprintBytes = optional(.footprintBytes) ?? 0
        processes = optional(.processes) ?? 0
    }

    /// CPU of the tree between two per-pid samples (ns), percent of one core over `elapsed` seconds: each pid's growth
    /// (a pid new since `previous`, or whose counter went backwards = reused, counts from zero); exited pids drop out.
    public static func cpuPercent(previous: [Int32: UInt64], current: [Int32: UInt64], elapsed: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        var used: UInt64 = 0
        for (pid, now) in current {
            let before = previous[pid] ?? 0
            used &+= now >= before ? now - before : now
        }
        return Double(used) / 1e9 / elapsed * 100
    }
}
