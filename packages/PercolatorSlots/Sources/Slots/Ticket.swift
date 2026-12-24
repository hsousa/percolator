import Foundation

/// One queued or running job: `pools/<pool>/tickets/<seq>-<pid>.json`. Decoding is tolerant (an older or newer `xcslot`
/// may have written it): only `seq`, `pid` and `pool` are required; every other key falls back to a default when it is
/// missing or has the wrong type, and unknown keys are ignored.
public struct Ticket: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1
    public static let maxCommandLength = 200

    public var formatVersion: Int
    public var seq: UInt64
    public var pid: Int32
    public var pool: String
    /// Always ≥ 1 (decoding clamps).
    public var weight: Int
    public var project: String
    public var worktree: String
    public var label: String
    /// argv joined by spaces, at most `maxCommandLength` characters.
    public var command: String
    public var enqueuedAt: Date
    public var admittedAt: Date?
    /// Seconds the job may run after `admittedAt` (nil = no cap). Written at enqueue; ≤ 0 decodes as nil.
    public var maxRun: Int?
    /// Seconds without activity before the holder's idle watchdog kills the job (nil = no idle watchdog). Written at enqueue; ≤ 0 decodes as nil.
    public var maxIdle: Int?
    /// Last activity a holder reported: the ticket file's mtime (`HeldTicket.touchActivity`), filled in by the scan for
    /// admitted tickets. Never written by enqueue.
    public var lastActivityAt: Date?
    /// Whether the run's build folder held no build yet at enqueue (`BuildState`, #751); nil = unknown (an unparsed
    /// command, an older writer). Its own `WeightSuggestion.Key`.
    public var cold: Bool?
    /// The writer orders the line by response ratio (#752): set by every enqueue since. nil = an older writer, which orders
    /// by `seq`; `Admission.order` ranks such tickets after the ratio-ranked ones so the two never wait on each other.
    public var ratioOrder: Bool?
    /// The build folder the run builds in (`BuildState.exclusiveFolder`, standardized path, #815): one running ticket per
    /// folder (`Admission`). nil = unknown or not a build (an older writer, a script, `test-without-building`); never blocks.
    public var buildFolder: String?
    /// The `seq` of the place this ticket inherited from an abandoned attempt of the same command (`AbandonedWait`,
    /// #1008); nil = its own. Ordered by `lineSeq`; older writers order by `seq` (they only under-prioritize it).
    public var orderSeq: UInt64?
    /// `commandHash(argv)` of the whole command (`command` is cut at `maxCommandLength`): what a retry matches on
    /// (`AbandonedWait`, #1008). nil = an older writer.
    public var commandHash: String?
    /// When the writer's process started (`QueueAPI.processStart` at enqueue): `cancel` signals only that process. nil =
    /// an older writer, or unreadable. Not `enqueuedAt`, which a retry inherits.
    public var writerStartedAt: Date?
    /// `run --prioritize-worktree` (#1561): while this ticket runs, its worktree's waiters go first in every other pool
    /// (`SlotStore.lenders`). nil = no.
    public var lendsPriority: Bool?
    /// The writer orders the line with lent priority: set by every enqueue since #1561. nil = an older writer, which
    /// doesn't see the lift; `Admission.order` never lifts its tickets, so the two never wait on each other.
    public var lentOrder: Bool?

    public init(
        formatVersion: Int = Ticket.currentFormatVersion, seq: UInt64, pid: Int32, pool: String, weight: Int,
        project: String, worktree: String, label: String, command: String, enqueuedAt: Date, admittedAt: Date? = nil,
        maxRun: Int? = nil, maxIdle: Int? = nil, lastActivityAt: Date? = nil, cold: Bool? = nil, ratioOrder: Bool? = true,
        buildFolder: String? = nil, orderSeq: UInt64? = nil, commandHash: String? = nil, writerStartedAt: Date? = nil,
        lendsPriority: Bool? = nil, lentOrder: Bool? = true
    ) {
        self.formatVersion = formatVersion
        self.seq = seq
        self.pid = pid
        self.pool = pool
        self.weight = max(1, weight)
        self.project = project
        self.worktree = worktree
        self.label = label
        self.command = String(command.prefix(Self.maxCommandLength))
        self.enqueuedAt = enqueuedAt
        self.admittedAt = admittedAt
        self.maxRun = maxRun.flatMap { $0 > 0 ? $0 : nil }
        self.maxIdle = maxIdle.flatMap { $0 > 0 ? $0 : nil }
        self.lastActivityAt = lastActivityAt
        self.cold = cold
        self.ratioOrder = ratioOrder
        self.buildFolder = buildFolder.flatMap { $0.isEmpty ? nil : $0 }
        self.orderSeq = orderSeq
        self.commandHash = commandHash
        self.writerStartedAt = writerStartedAt
        self.lendsPriority = lendsPriority
        self.lentOrder = lentOrder
    }

    /// 16 hex of FNV-1a 64 over `argv`, each argument followed by NUL (`["a b"]` and `["a", "b"]` differ).
    public static func commandHash(_ argv: [String]) -> String { fnv1a(argv.map { Array($0.utf8) }) }

    /// 16 hex of FNV-1a 64 over `parts`, each followed by a NUL byte.
    static func fnv1a(_ parts: [[UInt8]]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.flatMap({ (part: [UInt8]) -> [UInt8] in part + [0] }) {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// Where the line puts this ticket among same-tier ones: `orderSeq`, never later than its own `seq`.
    public var lineSeq: UInt64 { min(orderSeq ?? seq, seq) }

    /// The label as `status` and wait lines show it: `<label> (cold)` for a cold run.
    public var displayLabel: String { Self.displayLabel(label, cold: cold) }

    public static func displayLabel(_ label: String, cold: Bool?) -> String { cold == true ? "\(label) (cold)" : label }

    /// `argv` joined by spaces and truncated to `maxCommandLength`.
    public static func commandLine(_ argv: [String]) -> String {
        String(argv.joined(separator: " ").prefix(maxCommandLength))
    }

    enum CodingKeys: String, CodingKey {
        case formatVersion, seq, pid, pool, weight, project, worktree, label, command, enqueuedAt, admittedAt, maxRun, maxIdle, lastActivityAt, cold
        case ratioOrder, buildFolder, orderSeq, commandHash, writerStartedAt, lendsPriority, lentOrder
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(UInt64.self, forKey: .seq)
        pid = try c.decode(Int32.self, forKey: .pid)
        pool = try c.decode(String.self, forKey: .pool)
        formatVersion = (try? c.decodeIfPresent(Int.self, forKey: .formatVersion)) ?? Self.currentFormatVersion
        weight = max(1, (try? c.decodeIfPresent(Int.self, forKey: .weight)) ?? 1)
        project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
        worktree = (try? c.decodeIfPresent(String.self, forKey: .worktree)) ?? ""
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
        command = String(((try? c.decodeIfPresent(String.self, forKey: .command)) ?? "").prefix(Self.maxCommandLength))
        enqueuedAt = (try? c.decodeIfPresent(Date.self, forKey: .enqueuedAt)) ?? Date(timeIntervalSince1970: 0)
        admittedAt = (try? c.decodeIfPresent(Date.self, forKey: .admittedAt)) ?? nil
        maxRun = ((try? c.decodeIfPresent(Int.self, forKey: .maxRun)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
        maxIdle = ((try? c.decodeIfPresent(Int.self, forKey: .maxIdle)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
        lastActivityAt = (try? c.decodeIfPresent(Date.self, forKey: .lastActivityAt)) ?? nil
        cold = (try? c.decodeIfPresent(Bool.self, forKey: .cold)) ?? nil
        ratioOrder = (try? c.decodeIfPresent(Bool.self, forKey: .ratioOrder)) ?? nil
        buildFolder = ((try? c.decodeIfPresent(String.self, forKey: .buildFolder)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
        orderSeq = (try? c.decodeIfPresent(UInt64.self, forKey: .orderSeq)) ?? nil
        commandHash = ((try? c.decodeIfPresent(String.self, forKey: .commandHash)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
        writerStartedAt = (try? c.decodeIfPresent(Date.self, forKey: .writerStartedAt)) ?? nil
        lendsPriority = (try? c.decodeIfPresent(Bool.self, forKey: .lendsPriority)) ?? nil
        lentOrder = (try? c.decodeIfPresent(Bool.self, forKey: .lentOrder)) ?? nil
    }

    /// Whether this ticket's worktree is `root` or inside it (path-component prefix: `/a/wt` contains `/a/wt/x`, not `/a/wt2`).
    public func isInside(_ root: String) -> Bool { Self.path(worktree, isInside: root) }

    static func path(_ path: String, isInside root: String) -> Bool {
        var root = root
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        guard !root.isEmpty, !path.isEmpty else { return false }
        if path == root { return true }
        return path.hasPrefix(root == "/" ? root : root + "/")
    }
}

/// Coders shared by every store file: ISO 8601 dates with fractional seconds (plain ISO 8601 also accepted), sorted keys.
enum StoreCoding {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(storeText(date))
        }
        return encoder
    }

    /// `date` at the nearest millisecond, e.g. `2026-11-15T22:09:20.002Z`. Idempotent over a decode (#694): the formatter
    /// truncates, and a parsed `.002` is a hair below it, so formatting the date itself drifts re-encoded stamps 1 ms back.
    static func storeText(_ date: Date) -> String {
        let millis = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let fraction = ((millis % 1000) + 1000) % 1000
        let seconds = (millis - fraction) / 1000
        let whole = Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(Date.ISO8601FormatStyle())
        return whole.dropLast() + "." + String(fraction + 1000).dropFirst() + "Z"
    }

    /// The encoded ticket and the ticket as readers will decode it (dates keep millisecond precision on disk), so a
    /// holder's in-memory copy equals what other processes see.
    static func encodeRoundTrip(_ ticket: Ticket) throws -> (Data, Ticket) {
        let data = try encoder().encode(ticket)
        return (data, try decoder().decode(Ticket.self, from: data))
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not an ISO 8601 date: \(text.prefix(64))")
        }
        return decoder
    }
}
