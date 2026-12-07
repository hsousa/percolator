import Foundation

/// The `xcslot` JSON API (ADR 0030): what a client such as percolatord reads instead of the store. Every document and
/// `watch` line carries `"api": <version>`; within a version fields and kinds are only added, and decoding is lenient
/// (unknown keys ignored, a wrong-typed optional reads as absent, a bad list entry is dropped). A breaking change is a
/// new version selected with `--api`, the old one kept until clients move. Dependency-free: no `Slots` types.
public enum SlotsAPI {
    /// The version a client of this build asks for.
    public static let current = 1
    /// Every version this build's `xcslot` can print (`xcslot api`).
    public static let supported: [Int] = [1]

    /// Sorted keys, ISO 8601 dates with milliseconds.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(fractional))
        }
        return encoder
    }

    /// ISO 8601 with or without a fraction.
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? fractional.parse(text) { return date }
            if let date = try? whole.parse(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not an ISO 8601 date: \(text)"))
        }
        return decoder
    }

    /// One compact JSON line (no newline) for `value`.
    public static func line(_ value: some Encodable) throws -> String {
        String(decoding: try encoder().encode(value), as: UTF8.self)
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle()
}

/// `xcslot status --json` and each `watch --json` status line (`kind` `status`): the queue as xcslot sees it, with
/// every waiting job's line position and hold computed by xcslot's own admission rules.
public struct SlotsStatus: Codable, Sendable, Equatable {
    public static let kind = "status"

    public var api: Int
    public var pools: [Pool]
    /// Held or awaited device leases; nil = not probed (`watch` without `--devices`).
    public var devices: [Device]?

    public init(api: Int = SlotsAPI.current, pools: [Pool], devices: [Device]? = nil) {
        self.api = api
        self.pools = pools
        self.devices = devices
    }

    enum CodingKeys: String, CodingKey { case api, kind, pools, devices }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        pools = (try? c.decodeIfPresent(Lossy<Pool>.self, forKey: .pools))?.values ?? []
        devices = (try? c.decodeIfPresent(Lossy<Device>.self, forKey: .devices))?.values
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(pools, forKey: .pools)
        try c.encodeIfPresent(devices, forKey: .devices)
    }

    /// One pool: running jobs oldest admission first, waiting jobs in admission order.
    public struct Pool: Codable, Sendable, Equatable {
        public var name: String
        public var budget: Int
        /// Sum of the running jobs' weights.
        public var used: Int
        public var running: [Job]
        public var waiting: [Job]
        public var priority: Priority?
        /// The memory gate's level for this pool when not normal (`warn`, `critical`, or a newer level); nil = normal.
        public var memory: String?
        /// "Cores per build" in force (`SlotsCoresPerBuild.text`) and the host's active cores; the `xcode` pool only, nil
        /// from an older xcslot (#1299).
        public var coresPerBuild: String?
        public var cores: Int?

        public init(
            name: String, budget: Int, used: Int, running: [Job], waiting: [Job], priority: Priority? = nil, memory: String? = nil,
            coresPerBuild: String? = nil, cores: Int? = nil
        ) {
            self.name = name
            self.budget = budget
            self.used = used
            self.running = running
            self.waiting = waiting
            self.priority = priority
            self.memory = memory
            self.coresPerBuild = coresPerBuild
            self.cores = cores
        }

        enum CodingKeys: String, CodingKey { case name, budget, used, running, waiting, priority, memory, coresPerBuild, cores }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            budget = (try? c.decodeIfPresent(Int.self, forKey: .budget)) ?? 1
            running = (try? c.decodeIfPresent(Lossy<Job>.self, forKey: .running))?.values ?? []
            waiting = (try? c.decodeIfPresent(Lossy<Job>.self, forKey: .waiting))?.values ?? []
            used = (try? c.decodeIfPresent(Int.self, forKey: .used)) ?? running.reduce(0) { $0 + $1.weight }
            priority = try? c.decodeIfPresent(Priority.self, forKey: .priority)
            memory = try? c.decodeIfPresent(String.self, forKey: .memory)
            coresPerBuild = try? c.decodeIfPresent(String.self, forKey: .coresPerBuild)
            cores = try? c.decodeIfPresent(Int.self, forKey: .cores)
        }
    }

    /// A queued or running job (one xcslot ticket).
    public struct Job: Codable, Sendable, Equatable {
        public var seq: UInt64
        public var pid: Int32
        public var pool: String
        public var weight: Int
        public var project: String
        public var worktree: String
        public var label: String
        /// argv joined by spaces, cut at 200 characters.
        public var command: String
        public var enqueuedAt: Date
        /// Set while running.
        public var admittedAt: Date?
        /// Running jobs: the last activity its holder reported (idle watchdog).
        public var lastActivityAt: Date?
        /// Seconds it may run after `admittedAt` / without activity; nil = no cap.
        public var maxRun: Int?
        public var maxIdle: Int?
        /// The run's build folder held no build yet at enqueue.
        public var cold: Bool?
        /// The folder the run builds in: one running job per folder per pool.
        public var buildFolder: String?
        /// Waiting jobs: 1-based place in the pool's admission order.
        public var position: Int?
        /// Waiting jobs: what holds it other than the budget; nil = the budget (or nothing: it is about to run).
        public var hold: Hold?

        public init(
            seq: UInt64, pid: Int32, pool: String, weight: Int, project: String, worktree: String, label: String, command: String,
            enqueuedAt: Date, admittedAt: Date? = nil, lastActivityAt: Date? = nil, maxRun: Int? = nil, maxIdle: Int? = nil,
            cold: Bool? = nil, buildFolder: String? = nil, position: Int? = nil,
            hold: Hold? = nil
        ) {
            self.seq = seq
            self.pid = pid
            self.pool = pool
            self.weight = weight
            self.project = project
            self.worktree = worktree
            self.label = label
            self.command = command
            self.enqueuedAt = enqueuedAt
            self.admittedAt = admittedAt
            self.lastActivityAt = lastActivityAt
            self.maxRun = maxRun
            self.maxIdle = maxIdle
            self.cold = cold
            self.buildFolder = buildFolder
            self.position = position
            self.hold = hold
        }

        enum CodingKeys: String, CodingKey {
            case seq, pid, pool, weight, project, worktree, label, command, enqueuedAt, admittedAt, lastActivityAt, maxRun, maxIdle, cold
            case buildFolder, position, hold
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            seq = try c.decode(UInt64.self, forKey: .seq)
            pid = try c.decode(Int32.self, forKey: .pid)
            pool = try c.decode(String.self, forKey: .pool)
            weight = max(1, (try? c.decodeIfPresent(Int.self, forKey: .weight)) ?? 1)
            project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
            worktree = (try? c.decodeIfPresent(String.self, forKey: .worktree)) ?? ""
            label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
            command = (try? c.decodeIfPresent(String.self, forKey: .command)) ?? ""
            enqueuedAt = (try? c.decodeIfPresent(Date.self, forKey: .enqueuedAt)) ?? Date(timeIntervalSince1970: 0)
            admittedAt = (try? c.decodeIfPresent(Date.self, forKey: .admittedAt)) ?? nil
            lastActivityAt = (try? c.decodeIfPresent(Date.self, forKey: .lastActivityAt)) ?? nil
            maxRun = ((try? c.decodeIfPresent(Int.self, forKey: .maxRun)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
            maxIdle = ((try? c.decodeIfPresent(Int.self, forKey: .maxIdle)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
            cold = (try? c.decodeIfPresent(Bool.self, forKey: .cold)) ?? nil
            buildFolder = ((try? c.decodeIfPresent(String.self, forKey: .buildFolder)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
            position = ((try? c.decodeIfPresent(Int.self, forKey: .position)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
            hold = (try? c.decodeIfPresent(Hold.self, forKey: .hold)) ?? nil
        }
    }

    /// Why a waiting job doesn't run although the budget would let it (xcslot's `Admission` rules). `kind` is open: a
    /// newer xcslot may add kinds; a client shows an unknown one as a plain wait.
    public struct Hold: Codable, Sendable, Equatable {
        public static let memoryKind = "memory"
        public static let folderKind = "folder"
        public static let outsideKind = "outside"

        public var kind: String
        /// `memory`: the gate's level.
        public var level: String?
        /// `folder`, `outside`: the build folder.
        public var folder: String?
        /// `folder`: the `seq` of the same pool's job on it (running, or waiting ahead and getting in first).
        public var holder: UInt64?
        /// `outside`: the pid of the build outside the queue that locks the folder.
        public var pid: Int32?

        public init(kind: String, level: String? = nil, folder: String? = nil, holder: UInt64? = nil, pid: Int32? = nil) {
            self.kind = kind
            self.level = level
            self.folder = folder
            self.holder = holder
            self.pid = pid
        }

        public static func memory(_ level: String) -> Hold { Hold(kind: memoryKind, level: level) }
        public static func folder(_ folder: String, holder: UInt64) -> Hold { Hold(kind: folderKind, folder: folder, holder: holder) }
        public static func outside(_ folder: String, pid: Int32) -> Hold { Hold(kind: outsideKind, folder: folder, pid: pid) }

        enum CodingKeys: String, CodingKey { case kind, level, folder, holder, pid }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(String.self, forKey: .kind)
            level = (try? c.decodeIfPresent(String.self, forKey: .level)) ?? nil
            folder = (try? c.decodeIfPresent(String.self, forKey: .folder)) ?? nil
            holder = (try? c.decodeIfPresent(UInt64.self, forKey: .holder)) ?? nil
            pid = (try? c.decodeIfPresent(Int32.self, forKey: .pid)) ?? nil
        }
    }

    /// An unexpired `prioritize`: jobs inside `worktree` (minus `exclude`) go first until `until`.
    public struct Priority: Codable, Sendable, Equatable {
        public var worktree: String
        public var until: Date
        public var exclude: [String]?

        public init(worktree: String, until: Date, exclude: [String]? = nil) {
            self.worktree = worktree
            self.until = until
            self.exclude = exclude
        }

        enum CodingKeys: String, CodingKey { case worktree, until, exclude }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            worktree = try c.decode(String.self, forKey: .worktree)
            until = try c.decode(Date.self, forKey: .until)
            exclude = (try? c.decodeIfPresent([String].self, forKey: .exclude)) ?? nil
        }
    }

    /// One device's lease: its holder and waiters (oldest first).
    public struct Device: Codable, Sendable, Equatable {
        public var udid: String
        public var holder: Claim?
        public var waiting: [Claim]

        public init(udid: String, holder: Claim?, waiting: [Claim]) {
            self.udid = udid
            self.holder = holder
            self.waiting = waiting
        }

        enum CodingKeys: String, CodingKey { case udid, holder, waiting }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            udid = try c.decode(String.self, forKey: .udid)
            holder = (try? c.decodeIfPresent(Claim.self, forKey: .holder)) ?? nil
            waiting = (try? c.decodeIfPresent(Lossy<Claim>.self, forKey: .waiting))?.values ?? []
        }
    }

    public struct Claim: Codable, Sendable, Equatable {
        public var pid: Int32
        public var label: String
        public var project: String
        public var worktree: String
        /// Holder: when it acquired; waiter: when it started waiting.
        public var since: Date

        public init(pid: Int32, label: String, project: String, worktree: String, since: Date) {
            self.pid = pid
            self.label = label
            self.project = project
            self.worktree = worktree
            self.since = since
        }

        enum CodingKeys: String, CodingKey { case pid, label, project, worktree, since }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pid = try c.decode(Int32.self, forKey: .pid)
            label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
            project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
            worktree = (try? c.decodeIfPresent(String.self, forKey: .worktree)) ?? ""
            since = (try? c.decodeIfPresent(Date.self, forKey: .since)) ?? Date(timeIntervalSince1970: 0)
        }
    }
}

/// A `watch --json` line whose store couldn't be read (`kind` `unavailable`); the watch keeps going and prints a status
/// line once it reads again.
public struct SlotsUnavailable: Codable, Sendable, Equatable {
    public static let kind = "unavailable"

    public var api: Int
    public var reason: String

    public init(api: Int = SlotsAPI.current, reason: String) {
        self.api = api
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey { case api, kind, reason }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? ""
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(reason, forKey: .reason)
    }
}

/// One decoded `watch --json` line.
public enum SlotsWatchLine: Sendable, Equatable {
    case status(SlotsStatus)
    case unavailable(SlotsUnavailable)
    case screenRun(SlotsScreenRun)
    /// A kind this client doesn't know (a newer xcslot): skip it.
    case other(kind: String)
    /// A version this client didn't ask for.
    case unsupported(api: Int)
    /// Not a JSON object with an integer `api`.
    case malformed

    private struct Header: Decodable {
        var api: Int
        var kind: String?
    }

    /// A line without `kind` is a status line.
    public static func decode(_ line: some StringProtocol, api: Int = SlotsAPI.current) -> SlotsWatchLine {
        let data = Data(line.utf8)
        let decoder = SlotsAPI.decoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return .malformed }
        guard header.api == api else { return .unsupported(api: header.api) }
        switch header.kind ?? SlotsStatus.kind {
        case SlotsStatus.kind: return (try? decoder.decode(SlotsStatus.self, from: data)).map(SlotsWatchLine.status) ?? .malformed
        case SlotsUnavailable.kind:
            return (try? decoder.decode(SlotsUnavailable.self, from: data)).map(SlotsWatchLine.unavailable) ?? .malformed
        case SlotsScreenRun.kind:
            // Unreadable = skipped like an unknown kind: it says nothing about the queue.
            return (try? decoder.decode(SlotsScreenRun.self, from: data)).map(SlotsWatchLine.screenRun) ?? .other(kind: SlotsScreenRun.kind)
        case let kind: return .other(kind: kind)
        }
    }
}

/// A JSON array decoded element by element: an entry that doesn't decode is dropped, not the array.
struct Lossy<Element: Decodable>: Decodable {
    var values: [Element]

    private struct Skip: Decodable {}

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var values: [Element] = []
        while !container.isAtEnd {
            if let value = try? container.decode(Element.self) {
                values.append(value)
            } else {
                _ = try? container.decode(Skip.self)
            }
        }
        self.values = values
    }
}
