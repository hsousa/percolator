import Foundation

/// One activity sample of a running job (taken by `xcslot`'s watchdog every few seconds).
public struct ActivitySample: Sendable, Equatable {
    /// User+system CPU nanoseconds per process of the job's tree (child, its group, all descendants).
    public var cpu: [Int32: UInt64]
    /// Opaque output marker: any change means the job wrote output (fd 1/2 size/mtime, interposed byte counts).
    public var output: [Int64]

    public init(cpu: [Int32: UInt64], output: [Int64]) {
        self.cpu = cpu
        self.output = output
    }
}

/// Why the watchdog kills a job.
public enum WatchdogVerdict: Sendable, Equatable {
    case exceededMaxRun(Duration)
    case idle(Duration)

    /// The exit-124 stderr line.
    public var message: String {
        switch self {
        case .exceededMaxRun(let limit): WaitMessage.exceededMaxRun(limit)
        case .idle(let limit): WaitMessage.idleKilled(limit)
        }
    }

    /// `exceeded max run 60m` / `idle for 10m (no output, no CPU)`.
    public var reason: String {
        switch self {
        case .exceededMaxRun(let limit): "exceeded max run \(WaitMessage.limitText(limit))"
        case .idle(let limit): "idle for \(WaitMessage.limitText(limit)) (no output, no CPU)"
        }
    }

    /// stderr line before the diagnostics and the kill: `xcslot: <pool>:<seq> <reason>; process tree before the kill:`.
    public func treeHeading(pool: String, seq: UInt64) -> String {
        "xcslot: \(pool):\(seq) \(reason); process tree before the kill:"
    }
}

/// Watchdog decisions, pure (times are monotonic seconds; the CLI feeds `ContinuousClock` readings and samples).
/// - Run cap: `now - start ≥ maxRun` (time `xcslot` spent stopped by job control does not count).
/// - Idle: no activity for `maxIdle`. Activity = output marker changed, the set of tree pids changed, or the tree's CPU
///   grew by at least `minimumCPUShare` of the wall time since the previous sample (a hung test tree with idle runtime
///   threads and leftover children still burns 1–1.5 %, #470; one working thread is ≥ 100 %). CPU of processes in both
///   samples only (one that exited took its CPU with it; the pid change already counts).
/// - Publishing: the latest activity time, at most every `publishInterval` and only when there was new activity.
public struct WatchdogState: Sendable {
    public static let defaultSampleInterval: Double = 5
    public static let publishInterval: Double = 5
    public static let minimumCPUShare = 0.05

    public let maxRun: Duration?
    public let maxIdle: Duration?
    private(set) var start: Double
    public private(set) var lastActivity: Double
    private var previous: (sample: ActivitySample, at: Double)?
    private var lastPublished: Double?
    private var publishedActivity: Double?
    private var suspendedAt: Double?

    /// `.zero` (or nil) disables a limit.
    public init(maxRun: Duration?, maxIdle: Duration?, start: Double) {
        self.maxRun = maxRun.flatMap { $0 > .zero ? $0 : nil }
        self.maxIdle = maxIdle.flatMap { $0 > .zero ? $0 : nil }
        self.start = start
        lastActivity = start
    }

    /// Both limits off: no watchdog at all (no timers, no sampling, no interposition).
    public var isDisabled: Bool { maxRun == nil && maxIdle == nil }

    /// Only the idle watchdog samples activity (and needs output interposition).
    public var samplesActivity: Bool { maxIdle != nil }

    /// Records a sample; true when it shows activity since the previous one (the first sample is the baseline).
    @discardableResult
    public mutating func record(_ sample: ActivitySample, at now: Double) -> Bool {
        defer { previous = (sample, now) }
        guard suspendedAt == nil, let (before, then) = previous else { return false }
        var active = sample.output != before.output || Set(sample.cpu.keys) != Set(before.cpu.keys)
        if !active {
            var grown: UInt64 = 0
            for (pid, cpu) in sample.cpu {
                if let old = before.cpu[pid], cpu > old { grown += cpu - old }
            }
            let wall = max(0, now - then)
            active = Double(grown) / 1e9 >= max(wall * Self.minimumCPUShare, 1e-9)
        }
        if active { lastActivity = now }
        return active
    }

    /// The kill reason at `now`, if any (run cap first).
    public func verdict(at now: Double) -> WatchdogVerdict? {
        guard suspendedAt == nil else { return nil }
        if let maxRun, now - start >= maxRun.seconds { return .exceededMaxRun(maxRun) }
        if let maxIdle, now - lastActivity >= maxIdle.seconds { return .idle(maxIdle) }
        return nil
    }

    /// When the next tick is due: the next sample (idle on) or the run deadline, whichever is first. Nil = never.
    public func nextWake(after now: Double, sampleInterval: Double) -> Double? {
        guard suspendedAt == nil else { return nil }
        var wake: Double?
        if maxIdle != nil { wake = now + sampleInterval }
        if let maxRun { wake = min(wake ?? .infinity, start + maxRun.seconds) }
        return wake
    }

    /// The activity time to publish now (ticket mtime), or nil: only new activity, at most every `publishInterval`.
    public mutating func publication(at now: Double) -> Double? {
        guard lastActivity != publishedActivity, lastActivity > start else { return nil }
        if let lastPublished, now - lastPublished < Self.publishInterval { return nil }
        lastPublished = now
        publishedActivity = lastActivity
        return lastActivity
    }

    /// `xcslot` stops itself with its job (Ctrl-Z): the clocks stop until `resume`.
    public mutating func suspend(at now: Double) {
        if suspendedAt == nil { suspendedAt = now }
    }

    /// Back from a stop: the run deadline moves by the stopped time and the idle clock restarts (a stopped job is not hung;
    /// the CPU baseline is re-taken by the next sample).
    public mutating func resume(at now: Double) {
        guard let suspendedAt else { return }
        self.suspendedAt = nil
        start += max(0, now - suspendedAt)
        lastActivity = max(lastActivity, now)
        previous = nil
    }
}

extension Duration {
    /// Whole and fractional seconds.
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

/// A process of a job's tree as captured for a hang report.
public struct TreeProcess: Sendable, Equatable {
    public var pid: Int32
    public var ppid: Int32
    public var name: String
    public var arguments: String
    public var cpuNanoseconds: UInt64

    public init(pid: Int32, ppid: Int32, name: String, arguments: String, cpuNanoseconds: UInt64) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.arguments = arguments
        self.cpuNanoseconds = cpuNanoseconds
    }
}

/// Hang report text and naming (pure; `xcslot` captures the tree and runs `sample`).
public enum HangReport {
    public static let maxSamples = 8

    /// `<pool>-<seq>-<pid>-<yyyyMMdd-HHmmss>.txt` (local time).
    public static func fileName(pool: String, seq: UInt64, pid: Int32, date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func pad(_ value: Int?, _ width: Int) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let stamp = pad(parts.year, 4) + pad(parts.month, 2) + pad(parts.day, 2) + "-" + pad(parts.hour, 2) + pad(parts.minute, 2) + pad(parts.second, 2)
        return "\(pool)-\(seq)-\(pid)-\(stamp).txt"
    }

    /// Depth of each process below the tree's roots (a process whose parent is not in the tree is a root).
    static func depths(_ tree: [TreeProcess]) -> [Int32: Int] {
        let parent = Dictionary(tree.map { ($0.pid, $0.ppid) }, uniquingKeysWith: { first, _ in first })
        var depths: [Int32: Int] = [:]
        func depth(_ pid: Int32, _ seen: Set<Int32>) -> Int {
            if let known = depths[pid] { return known }
            guard let ppid = parent[pid], parent[ppid] != nil, !seen.contains(ppid) else { return 0 }
            let value = depth(ppid, seen.union([pid])) + 1
            depths[pid] = value
            return value
        }
        for process in tree { depths[process.pid] = depth(process.pid, []) }
        return depths
    }

    /// Tree order (roots by pid, children under their parent by pid), indented two spaces per level:
    /// `  <pid> ppid <ppid> cpu <s>s <name>: <args>`.
    public static func treeLines(_ tree: [TreeProcess]) -> [String] {
        let pids = Set(tree.map(\.pid))
        let children = Dictionary(grouping: tree, by: \.ppid)
        var lines: [String] = []
        var visited: Set<Int32> = []
        func walk(_ process: TreeProcess, level: Int) {
            guard visited.insert(process.pid).inserted else { return }
            lines.append(String(repeating: "  ", count: level + 1) + line(process))
            for child in (children[process.pid] ?? []).sorted(by: { $0.pid < $1.pid }) { walk(child, level: level + 1) }
        }
        for root in tree.filter({ !pids.contains($0.ppid) || $0.ppid == $0.pid }).sorted(by: { $0.pid < $1.pid }) { walk(root, level: 0) }
        // A parent cycle has no root: list what is left flat.
        for process in tree.sorted(by: { $0.pid < $1.pid }) where !visited.contains(process.pid) { walk(process, level: 0) }
        return lines
    }

    static func line(_ process: TreeProcess) -> String {
        let cpu = String(format: "%.2f", Double(process.cpuNanoseconds) / 1e9)
        let args = process.arguments.isEmpty ? "" : ": \(process.arguments.prefix(300))"
        return "\(process.pid) ppid \(process.ppid) cpu \(cpu)s \(process.name)\(args)"
    }

    /// Up to `maxSamples` pids to `sample`, leaf-first: leaves (no child in the tree) deepest first, then the rest
    /// deepest first; ties by pid.
    public static func sampleOrder(_ tree: [TreeProcess], limit: Int = maxSamples) -> [Int32] {
        let depths = depths(tree)
        let parents = Set(tree.map(\.ppid))
        return tree.sorted { lhs, rhs in
            let lhsLeaf = !parents.contains(lhs.pid), rhsLeaf = !parents.contains(rhs.pid)
            if lhsLeaf != rhsLeaf { return lhsLeaf }
            let lhsDepth = depths[lhs.pid] ?? 0, rhsDepth = depths[rhs.pid] ?? 0
            if lhsDepth != rhsDepth { return lhsDepth > rhsDepth }
            return lhs.pid < rhs.pid
        }
        .prefix(max(0, limit)).map(\.pid)
    }

    /// Up to `limit` pids for a stall report, most CPU first: the test process itself, not the idle leaves (a `sleep` of
    /// a fake) a hang report's leaf-first order would pick in a busy test run; ties by pid.
    public static func stallSampleOrder(_ tree: [TreeProcess], limit: Int = maxSamples) -> [Int32] {
        tree.sorted { $0.cpuNanoseconds != $1.cpuNanoseconds ? $0.cpuNanoseconds > $1.cpuNanoseconds : $0.pid < $1.pid }
            .prefix(max(0, limit)).map(\.pid)
    }

    /// Hang report header + tree; sample sections are appended by the caller.
    public static func header(verdict: WatchdogVerdict, ticket: Ticket, childPid: Int32, date: Date, tree: [TreeProcess]) -> String {
        header(reason: verdict.message, ticket: ticket, childPid: childPid, date: date, tree: tree)
    }

    /// Reason of a stall report: written once per run when the first test exceeds its time limit, without a kill. A
    /// whole-run stall (most tests timing out at once, #496) is only explainable by what the process did then; by the
    /// time an idle or run-cap kill reports, the stall is long over.
    public static let stallReason = "a test exceeded its time limit (stall snapshot; the job keeps running)"

    /// `stall-` + `fileName(…)`: never taken for a hang report (`scripts/test.sh` prints the newest of those on 124).
    public static func stallFileName(pool: String, seq: UInt64, pid: Int32, date: Date, timeZone: TimeZone = .current) -> String {
        "stall-" + fileName(pool: pool, seq: seq, pid: pid, date: date, timeZone: timeZone)
    }

    public static func header(reason: String, ticket: Ticket, childPid: Int32, date: Date, tree: [TreeProcess]) -> String {
        let at = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: false))
        var text = """
            xcslot hang report
            reason: \(reason)
            time: \(at)
            ticket: \(ticket.pool):\(ticket.seq) (xcslot pid \(ticket.pid), child pid \(childPid))
            label: \(ticket.label)
            command: \(ticket.command)
            worktree: \(ticket.worktree)

            process tree:

            """
        for line in treeLines(tree) { text += line + "\n" }
        return text
    }

    /// Heading of the unfinished-tests section; each test follows on its own line indented two spaces, then a blank
    /// line (`scripts/test.sh` reads it on exit 124).
    public static let unfinishedTestsHeading = "== tests started, not finished (most recent first) =="

    /// Unfinished tests and suites, then the last output; nil `output` = not captured (fd 1/2 a terminal, or a pipe
    /// with the idle watchdog off).
    public static func outputSections(_ output: OutputLog.Summary?) -> String {
        guard let output else {
            return "\n\(unfinishedTestsHeading)\n  (unknown: output not captured)\n\n== last output ==\n"
                + "(not captured: fd 1/2 a terminal, or a pipe with the idle watchdog off)\n"
        }
        func list(_ names: [String]) -> String { names.isEmpty ? "  (none seen)\n" : names.map { "  \($0)\n" }.joined() }
        var text = "\n\(unfinishedTestsHeading)\n" + list(output.unfinishedTests)
        text += "\n== suites started, not finished (most recent first) ==\n" + list(output.unfinishedSuites)
        let dropped = output.dropped > 0 ? "; \(output.dropped) earlier lines dropped" : ""
        text += "\n== last output (\(output.lines.count) lines\(dropped)) ==\n"
        text += output.lines.isEmpty ? "(no output)\n" : output.lines.map { $0 + "\n" }.joined()
        return text
    }

    /// One stderr line naming the unfinished tests (nil when none are known).
    public static func unfinishedTestsLine(_ output: OutputLog.Summary?) -> String? {
        guard let tests = output?.unfinishedTests, !tests.isEmpty else { return nil }
        return "xcslot: tests started, not finished: " + tests.joined(separator: ", ")
    }

    /// The `sample` section for one process.
    public static func sampleSection(pid: Int32, name: String, output: String?) -> String {
        "\n== sample \(pid) (\(name)) ==\n" + (output.map { $0.isEmpty ? "(empty)\n" : $0 } ?? "(no sample: failed or timed out)\n")
    }
}

/// Environment knobs of the watchdog (test hooks; production uses the defaults).
public enum WatchdogEnvironment {
    /// `XCSLOT_ACTIVITY_INTERVAL` (seconds, > 0, fractions allowed), default 5.
    public static func sampleInterval(_ environment: [String: String]) -> Double {
        positiveSeconds(environment["XCSLOT_ACTIVITY_INTERVAL"]) ?? WatchdogState.defaultSampleInterval
    }

    /// `XCSLOT_KILL_GRACE` (seconds between SIGTERM and SIGKILL, ≥ 0), default 5.
    public static func killGrace(_ environment: [String: String]) -> Double {
        nonNegativeSeconds(environment["XCSLOT_KILL_GRACE"]) ?? 5
    }

    /// `XCSLOT_REAP_GRACE` (seconds past `maxRun` before another `xcslot` reaps a holder, ≥ 0), default
    /// `SlotStore.overdueGrace`.
    public static func reapGrace(_ environment: [String: String]) -> TimeInterval {
        nonNegativeSeconds(environment["XCSLOT_REAP_GRACE"]) ?? SlotStore.overdueGrace
    }

    /// `XCSLOT_HEARTBEAT_INTERVAL` (seconds, > 0, fractions allowed) between ticket heartbeats, default 30.
    public static func heartbeatInterval(_ environment: [String: String]) -> Double {
        positiveSeconds(environment["XCSLOT_HEARTBEAT_INTERVAL"]) ?? 30
    }

    /// `XCSLOT_METER_INTERVAL` (seconds, > 0, fractions allowed) between peak-memory samples of a run's tree (#683), default 1.
    public static func meterInterval(_ environment: [String: String]) -> Double {
        positiveSeconds(environment["XCSLOT_METER_INTERVAL"]) ?? 1
    }

    /// `XCSLOT_SAMPLE` (the `sample` binary), default `/usr/bin/sample`.
    public static func sampleTool(_ environment: [String: String]) -> String {
        environment["XCSLOT_SAMPLE"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin/sample"
    }

    static func positiveSeconds(_ text: String?) -> Double? {
        nonNegativeSeconds(text).flatMap { $0 > 0 ? $0 : nil }
    }

    static func nonNegativeSeconds(_ text: String?) -> Double? {
        guard let text, let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite, value >= 0 else { return nil }
        return value
    }
}
