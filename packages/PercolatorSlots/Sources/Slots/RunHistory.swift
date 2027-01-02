import Darwin
import Foundation

/// One finished queued run (#683): `<store>/history/runs.jsonl`, one JSON object per line. Decoding is tolerant like
/// `Ticket`: only `pool`, `seq` and `endedAt` are required; anything else missing or of the wrong type gets a default,
/// unknown keys are ignored (and kept on disk: pruning copies raw lines).
public struct RunRecord: Codable, Sendable, Equatable {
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
    /// The pool budget the admitting attempt read.
    public var budget: Int?
    /// Weight the other holders ran with at admission (`HeldTicket.usedAtAdmission`).
    public var usedAtAdmission: Int?
    /// `XCSLOT_JOBS` the run got.
    public var jobs: Int?
    /// `activeProcessorCount` of the machine.
    public var cores: Int?
    /// When `xcslot run` began (before any device-lease wait or a yielded earlier ticket); nil from older writers.
    public var startedAt: Date?
    public var enqueuedAt: Date
    public var admittedAt: Date?
    public var endedAt: Date
    /// xcslot's exit status for the run (child status, signal n = 128+n, 124 watchdog kill).
    public var exit: Int32
    /// User + system CPU of every descendant that was reaped (`RUSAGE_CHILDREN`); orphans adopted by launchd are missed,
    /// and a hang/stall report's `sample` helpers (spawned by xcslot itself) are included.
    public var cpuSeconds: Double?
    /// Highest sampled sum of the tree's physical footprints.
    public var peakMemoryBytes: UInt64?
    /// `RunQoS` raw value the child was spawned with (#686); nil from older writers.
    public var qos: String?
    /// The ticket's `cold` (#751); nil = unknown or an older writer, keyed as warm.
    public var cold: Bool?
    /// Distinct failed tests (first `FailedTests.maxNames`) and how many in all (#759); nil = output not captured or an
    /// older writer.
    public var failedTests: [String]?
    public var failedTestCount: Int?
    /// The ticket's `buildFolder` (#815); nil = none or an older writer.
    public var buildFolder: String?
    /// Some admission attempt found the build folder held (`AdmissionResult.waitingForFolder`); nil = never or an older
    /// writer.
    public var folderWait: Bool?
    /// The memory gate held the run (#1738); nil = never or an older writer.
    public var memoryHold: MemoryHold?
    /// The tests that failed in the run before and passed in this one, their suites' second run (`TestRerun`, #1602; first
    /// `FailedTests.maxNames`), and how many in all; nil = none or an older writer.
    public var flakyTests: [String]?
    public var flakyTestCount: Int?

    public init(
        formatVersion: Int = RunRecord.currentFormatVersion, pool: String, seq: UInt64, pid: Int32, label: String, command: String,
        project: String, worktree: String, weight: Int, budget: Int?, usedAtAdmission: Int?, jobs: Int?, cores: Int?,
        startedAt: Date? = nil, enqueuedAt: Date, admittedAt: Date?, endedAt: Date, exit: Int32, cpuSeconds: Double?,
        peakMemoryBytes: UInt64?, qos: String? = nil, cold: Bool? = nil, failedTests: [String]? = nil, failedTestCount: Int? = nil,
        buildFolder: String? = nil, folderWait: Bool? = nil, memoryHold: MemoryHold? = nil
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
        self.budget = budget
        self.usedAtAdmission = usedAtAdmission
        self.jobs = jobs
        self.cores = cores
        self.startedAt = startedAt
        self.enqueuedAt = enqueuedAt
        self.admittedAt = admittedAt
        self.endedAt = endedAt
        self.exit = exit
        self.cpuSeconds = cpuSeconds
        self.peakMemoryBytes = peakMemoryBytes
        self.qos = qos
        self.cold = cold
        self.failedTests = failedTests
        self.failedTestCount = failedTestCount
        self.buildFolder = buildFolder
        self.folderWait = folderWait
        self.memoryHold = memoryHold
    }

    /// The record of `ticket` (admitted) ending now.
    public init(
        ticket: Ticket, startedAt: Date?, budget: Int?, usedAtAdmission: Int?, jobs: Int?, cores: Int?, endedAt: Date, exit: Int32,
        cpuSeconds: Double?, peakMemoryBytes: UInt64?, qos: String? = nil, failed: FailedTests? = nil, folderWait: Bool? = nil,
        memoryHold: MemoryHold? = nil
    ) {
        self.init(
            pool: ticket.pool, seq: ticket.seq, pid: ticket.pid, label: ticket.label, command: ticket.command, project: ticket.project,
            worktree: ticket.worktree, weight: ticket.weight, budget: budget, usedAtAdmission: usedAtAdmission, jobs: jobs, cores: cores,
            startedAt: startedAt, enqueuedAt: ticket.enqueuedAt, admittedAt: ticket.admittedAt, endedAt: endedAt, exit: exit, cpuSeconds: cpuSeconds,
            peakMemoryBytes: peakMemoryBytes, qos: qos, cold: ticket.cold, failedTests: failed?.names, failedTestCount: failed?.count,
            buildFolder: ticket.buildFolder, folderWait: folderWait, memoryHold: memoryHold
        )
    }

    /// Seconds from the run's start (`startedAt`, else `enqueuedAt`) to admission (0 without `admittedAt`).
    public var waitSeconds: TimeInterval {
        let from = min(startedAt ?? enqueuedAt, enqueuedAt)
        return max(0, (admittedAt ?? enqueuedAt).timeIntervalSince(from))
    }

    /// Seconds from admission to the end.
    public var runSeconds: TimeInterval { max(0, endedAt.timeIntervalSince(admittedAt ?? enqueuedAt)) }

    enum CodingKeys: String, CodingKey {
        case formatVersion, pool, seq, pid, label, command, project, worktree, weight, budget, usedAtAdmission, jobs, cores
        case startedAt, enqueuedAt, admittedAt, endedAt, exit, cpuSeconds, peakMemoryBytes, qos, cold
        case failedTests, failedTestCount, buildFolder, folderWait, flakyTests, flakyTestCount, memoryHold
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pool = try c.decode(String.self, forKey: .pool)
        seq = try c.decode(UInt64.self, forKey: .seq)
        endedAt = try c.decode(Date.self, forKey: .endedAt)
        func optional<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
        formatVersion = optional(.formatVersion) ?? Self.currentFormatVersion
        pid = optional(.pid) ?? 0
        label = optional(.label) ?? ""
        command = optional(.command) ?? ""
        project = optional(.project) ?? ""
        worktree = optional(.worktree) ?? ""
        weight = max(1, optional(.weight) ?? 1)
        budget = optional(.budget)
        usedAtAdmission = optional(.usedAtAdmission)
        jobs = optional(.jobs)
        cores = optional(.cores)
        startedAt = optional(.startedAt)
        enqueuedAt = optional(.enqueuedAt) ?? endedAt
        admittedAt = optional(.admittedAt)
        exit = optional(.exit) ?? 0
        cpuSeconds = optional(.cpuSeconds)
        peakMemoryBytes = optional(.peakMemoryBytes)
        qos = optional(.qos)
        cold = optional(.cold)
        failedTests = optional(.failedTests)
        failedTestCount = optional(.failedTestCount)
        buildFolder = optional(.buildFolder)
        folderWait = optional(.folderWait)
        flakyTests = optional(.flakyTests)
        flakyTestCount = optional(.flakyTestCount)
        memoryHold = optional(.memoryHold)
    }
}

/// The run history: `<root>/history/runs.jsonl` (a subdirectory, so appends never wake waiters watching the store root),
/// written under `<root>/history/.lock`. An append adds one line (`O_APPEND`); once the file passes `pruneAbove` it is
/// read, pruned (`pruned`) and renamed over. Readers need no lock.
public struct RunHistory: Sendable {
    public static let maxAge: TimeInterval = 30 * 24 * 3600
    public static let maxRecords = 5000
    /// The file size that triggers a prune: well above `maxRecords` records (~0.9 KB each), so it runs every ~1000 appends.
    public static let pruneBytes = 6 * 1024 * 1024
    /// A file over this is not read (`records()` = none); the next prune starts it over with the new record.
    static let maxBytes = 8 * 1024 * 1024
    /// How long an append waits for the lock before giving up (the run's exit must never hang on its history).
    public static let lockWait: TimeInterval = 2

    public let dir: URL

    public init(root: URL) { dir = root.appending(path: "history", directoryHint: .isDirectory) }

    public var file: URL { dir.appending(path: "runs.jsonl") }
    var lockPath: String { dir.appending(path: ".lock").path }

    /// Appends `record`; past `pruneAbove` bytes also drops lines older than `maxAge` (by `now`), undecodable lines and all
    /// but the newest `maxRecords`. Throws (writing nothing) when the lock stays held for `lockWait`, and throws without
    /// replacing the file when it can't be read for a prune.
    public func append(
        _ record: RunRecord, now: Date = Date(), pruneAbove: Int = RunHistory.pruneBytes, lockWait: TimeInterval = RunHistory.lockWait
    ) throws {
        try StoreFiles.createDirectory(dir)
        let line = try StoreCoding.encoder().encode(record) + Data("\n".utf8)
        try FileLock.withLock(at: lockPath, waitingAtMost: lockWait) {
            let fd = try FileLock.open(file.path, flags: O_WRONLY | O_CREAT | O_APPEND)
            defer { FileLock.close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw SlotError.system("fstat \(file.path)", errno) }
            // A crashed writer's torn last line must not swallow ours.
            let separator = info.st_size > 0 && !Self.endsWithNewline(file) ? Data("\n".utf8) : Data()
            try FileLock.writeAll(fd, separator + line)
            guard Int(info.st_size) + separator.count + line.count > pruneAbove else { return }
            try StoreFiles.sweepTemps(in: dir)
            let text = try Self.readForPrune(file)
            let kept = Self.pruned(lines: text, now: now, keep: Self.maxRecords)
            let rewritten = kept.isEmpty ? line : Data((kept.joined(separator: "\n") + "\n").utf8)
            try StoreFiles.writeAtomically(rewritten, to: file)
        }
    }

    /// Whether `url`'s last byte is a newline (an unreadable or empty file counts as yes: nothing to repair).
    private static func endsWithNewline(_ url: URL) -> Bool {
        guard let fd = try? FileLock.open(url.path, flags: O_RDONLY) else { return true }
        defer { FileLock.close(fd) }
        var last: UInt8 = 0
        let end = lseek(fd, -1, SEEK_END)
        return end < 0 || pread(fd, &last, 1, end) != 1 || last == 0x0A
    }

    /// The file's text for a prune: oversized = "" (start over); unreadable throws (never replace what we can't read).
    private static func readForPrune(_ url: URL) throws -> String {
        let fd = try FileLock.open(url.path, flags: O_RDONLY)
        defer { FileLock.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw SlotError.system("fstat \(url.path)", errno) }
        if info.st_size > maxBytes { return "" }
        guard let data = StoreFiles.read(fd: fd, limit: maxBytes) else { throw SlotError.system("read \(url.path)", EIO) }
        return String(decoding: data, as: UTF8.self)
    }

    /// Every decodable record, oldest first. Missing, unreadable or oversized file: none. Never writes.
    public func records() -> [RunRecord] {
        guard let data = StoreFiles.read(file, limit: Self.maxBytes) else { return [] }
        let decoder = StoreCoding.decoder()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { try? decoder.decode(RunRecord.self, from: Data($0.utf8)) }
    }

    /// The raw lines of `text` that decode as a `RunRecord` ending within `maxAge` of `now`, newest `keep` of them, in
    /// file order. Raw, so fields a newer `xcslot` wrote survive.
    static func pruned(lines text: String, now: Date, maxAge: TimeInterval = maxAge, keep: Int) -> [String] {
        let decoder = StoreCoding.decoder()
        let fresh = text.split(separator: "\n").filter { line in
            guard let record = try? decoder.decode(RunRecord.self, from: Data(line.utf8)) else { return false }
            return now.timeIntervalSince(record.endedAt) <= maxAge
        }
        return fresh.suffix(max(0, keep)).map(String.init)
    }

    /// A `xcslot history --json` element: the record's fields plus its key's `WeightSuggestion` (omitted when none).
    public struct Entry: Encodable {
        public var record: RunRecord
        public var suggestedWeight: Int?

        public init(record: RunRecord, suggestedWeight: Int?) {
            self.record = record
            self.suggestedWeight = suggestedWeight
        }

        enum CodingKeys: String, CodingKey { case suggestedWeight }

        public func encode(to encoder: any Encoder) throws {
            try record.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(suggestedWeight, forKey: .suggestedWeight)
        }
    }

    /// `xcslot history`: one row per record (oldest first): ended, pool, project/worktree, label, weight/budget, the
    /// key's suggested weight (`suggestions`, `-` = none), wait, run, exit, CPU, peak memory. Columns padded to their
    /// widest cell. A record with failed tests is followed by a `failedLine`.
    public static func table(
        _ records: [RunRecord], suggestions: [WeightSuggestion.Key: Int] = [:], timeZone: TimeZone = .current
    ) -> String {
        guard !records.isEmpty else { return "no runs recorded" }
        var style = Date.VerbatimFormatStyle(
            format: "\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: timeZone, calendar: Calendar(identifier: .gregorian)
        )
        style.locale = Locale(identifier: "en_US_POSIX")
        let header = ["ended", "pool", "where", "label", "w/budget", "sugg", "wait", "run", "exit", "cpu", "peak"]
        let rows = records.map { record in
            [
                record.endedAt.formatted(style), record.pool, WaitMessage.place(project: record.project, worktree: record.worktree),
                Ticket.displayLabel(record.label, cold: record.cold), "\(record.weight)/\(record.budget.map(String.init) ?? "?")",
                suggestions[WeightSuggestion.Key(record)].map(String.init) ?? "-", WaitMessage.elapsed(record.waitSeconds),
                WaitMessage.elapsed(record.runSeconds), "\(record.exit)", record.cpuSeconds.map { WaitMessage.elapsed($0) } ?? "?",
                record.peakMemoryBytes.map(memory) ?? "?",
            ]
        }
        let all = [header] + rows
        // Characters, not UTF-16 units (`padding(toLength:)` would cut an emoji label).
        let widths = header.indices.map { column in all.map { $0[column].count }.max() ?? 0 }
        let lines = all.map { row in
            row.enumerated().map { column, text in
                column == row.count - 1 ? text : text + String(repeating: " ", count: widths[column] - text.count)
            }.joined(separator: "  ")
        }
        // A row with failed tests gets them on the next line (#759), one that waited for its build folder that (#815), one held for memory that (#1738), a second run its flaky tests (#1602).
        return ([lines[0]] + zip(records, lines.dropFirst()).flatMap { record, line in
            [line] + [failedLine(record), flakyLine(record), folderLine(record), record.memoryHold.map { "  " + $0.summary }].compactMap(\.self)
        }).joined(separator: "\n")
    }

    /// `  failed 5: a(), b(), +3 more`; nil when none failed or unknown.
    static func failedLine(_ record: RunRecord) -> String? {
        testsLine("failed", names: record.failedTests, count: record.failedTestCount)
    }

    /// `  flaky 1: a()`; nil when none was (#1602).
    static func flakyLine(_ record: RunRecord) -> String? {
        testsLine("flaky", names: record.flakyTests, count: record.flakyTestCount)
    }

    private static func testsLine(_ word: String, names: [String]?, count: Int?) -> String? {
        guard let names, !names.isEmpty else { return nil }
        let count = max(count ?? names.count, names.count)
        let more = count > names.count ? ", +\(count - names.count) more" : ""
        return "  \(word) \(count): " + names.joined(separator: ", ") + more
    }

    /// `  waited for build folder <folder>`; nil when it never waited for it (#815).
    static func folderLine(_ record: RunRecord) -> String? {
        guard record.folderWait == true else { return nil }
        return "  waited for build folder " + (record.buildFolder ?? "?")
    }

    /// `512M`, `1.5G`.
    static func memory(_ bytes: UInt64) -> String {
        let mib = Double(bytes) / 1_048_576
        return mib < 1024 ? "\(Int(mib.rounded()))M" : String(format: "%.1fG", mib / 1024)
    }
}

extension SlotStore {
    public var history: RunHistory { RunHistory(root: root) }
}
