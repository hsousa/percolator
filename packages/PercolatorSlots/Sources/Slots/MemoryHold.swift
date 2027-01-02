import Foundation

/// How long the memory gate alone held a run, per level, and what used memory meanwhile (#1738). `RunRecord.memoryHold`.
public struct MemoryHold: Codable, Sendable, Equatable {
    public var warnSeconds: Double
    public var criticalSeconds: Double
    /// Taken when the hold began, and again when the level rose past the last sample's; nil = none, or not decodable.
    public var usage: MemoryUsage?

    public init(warnSeconds: Double = 0, criticalSeconds: Double = 0, usage: MemoryUsage? = nil) {
        self.warnSeconds = warnSeconds
        self.criticalSeconds = criticalSeconds
        self.usage = usage
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        warnSeconds = (try? c.decodeIfPresent(Double.self, forKey: .warnSeconds)) ?? 0
        criticalSeconds = (try? c.decodeIfPresent(Double.self, forKey: .criticalSeconds)) ?? 0
        usage = (try? c.decodeIfPresent(MemoryUsage.self, forKey: .usage)) ?? nil
    }

    public var seconds: Double { warnSeconds + criticalSeconds }

    /// `held for memory 5m00s (warn 4m00s, critical 1m00s): <usage>`, for `xcslot history`.
    var summary: String {
        let levels = [(MemoryPressure.warn, warnSeconds), (.critical, criticalSeconds)].filter { $0.1 > 0 }
            .map { "\($0.rawValue) \(WaitMessage.elapsed($1))" }
        let users = usage?.summary ?? ""
        return "held for memory \(WaitMessage.elapsed(seconds))" + (levels.isEmpty ? "" : " (\(levels.joined(separator: ", ")))")
            + (users.isEmpty ? "" : ": \(users)")
    }
}

/// Adds up a run's memory holds across its admission attempts, device yields included. Pure: the caller passes the time.
public struct MemoryHoldTimer: Sendable {
    /// nil until the gate first held the run.
    public private(set) var hold: MemoryHold?
    private var since: (level: MemoryPressure, at: ContinuousClock.Instant)?
    private var sampled: MemoryPressure = .normal

    public init() {}

    /// One admission attempt: `level` when only the memory gate held it (`.waitingForMemory`), else nil. The time since the
    /// attempt before counts for that one's level. True = take a sample (`sample(_:)`): first hold, or a higher level.
    public mutating func attempt(heldAt level: MemoryPressure?, now: ContinuousClock.Instant) -> Bool {
        if let since {
            let elapsed = (now - since.at) / .seconds(1)
            if since.level == .critical { hold?.criticalSeconds += elapsed } else { hold?.warnSeconds += elapsed }
        }
        since = level.map { ($0, now) }
        guard let level else { return false }
        if hold == nil { hold = MemoryHold() }
        return sampled == .normal || (sampled == .warn && level == .critical)
    }

    public mutating func sample(_ usage: MemoryUsage) {
        sampled = usage.level
        hold?.usage = usage
    }
}

/// What used the Mac's memory at one moment. Process names only, never paths or arguments.
public struct MemoryUsage: Codable, Sendable, Equatable {
    public struct Group: Codable, Sendable, Equatable {
        /// Runs, simulators or VMs, not processes.
        public var count: Int
        public var bytes: UInt64

        public init(count: Int, bytes: UInt64) {
            self.count = count
            self.bytes = bytes
        }
    }

    public struct Other: Codable, Sendable, Equatable {
        public var name: String
        /// Summed over the processes with this name.
        public var bytes: UInt64

        public init(name: String, bytes: UInt64) {
            self.name = name
            self.bytes = bytes
        }
    }

    /// One process as the sampler reads it; `bytes` nil = not readable (another user's).
    public struct Process: Sendable, Equatable {
        public var pid: Int32
        public var parent: Int32
        public var group: Int32
        public var name: String
        public var bytes: UInt64?

        public init(pid: Int32, parent: Int32, group: Int32, name: String, bytes: UInt64?) {
            self.pid = pid
            self.parent = parent
            self.group = group
            self.name = name
            self.bytes = bytes
        }
    }

    public static let maxOthers = 5
    static let maxName = 64
    static let simulatorName = "launchd_sim"
    static let vmName = "com.apple.Virtualization.VirtualMachine"

    public var level: MemoryPressure
    /// Running tickets of every pool, without the simulators and VMs they use.
    public var runs: Group
    public var simulators: Group
    public var vms: Group
    /// The largest other processes by name, largest first.
    public var others: [Other]
    /// Processes whose memory could not be read: in no group.
    public var unreadable: Int
    /// Free, file-backed and purgeable memory.
    public var availableBytes: UInt64?
    public var swapUsedBytes: UInt64?

    public init(
        level: MemoryPressure, runs: Group, simulators: Group, vms: Group, others: [Other], unreadable: Int,
        availableBytes: UInt64? = nil, swapUsedBytes: UInt64? = nil
    ) {
        self.level = level
        self.runs = runs
        self.simulators = simulators
        self.vms = vms
        self.others = others
        self.unreadable = unreadable
        self.availableBytes = availableBytes
        self.swapUsedBytes = swapUsedBytes
    }

    /// Groups `processes`, each counted once. `runs` = the running tickets' pids (`xcslot`).
    public init(
        level: MemoryPressure, processes: [Process], runs: Set<Int32>, availableBytes: UInt64? = nil, swapUsedBytes: UInt64? = nil
    ) {
        let byPid = Dictionary(processes.map { ($0.pid, $0) }) { first, _ in first }
        var queued = Group(count: runs.count, bytes: 0), simulators = Group(count: 0, bytes: 0), vms = Group(count: 0, bytes: 0)
        var others: [String: UInt64] = [:], unreadable = 0
        for process in processes {
            if process.name == Self.simulatorName { simulators.count += 1 }
            if process.name == Self.vmName { vms.count += 1 }
            guard let bytes = process.bytes else {
                unreadable += 1
                continue
            }
            switch Self.owner(of: process, in: byPid, runs: runs) {
            case .simulator: simulators.bytes += bytes
            case .vm: vms.bytes += bytes
            case .run: queued.bytes += bytes
            case nil: others[String(process.name.prefix(Self.maxName)), default: 0] += bytes
            }
        }
        let largest = others.map { Other(name: $0.key, bytes: $0.value) }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }.prefix(Self.maxOthers)
        self.init(
            level: level, runs: queued, simulators: simulators, vms: vms, others: Array(largest), unreadable: unreadable,
            availableBytes: availableBytes, swapUsedBytes: swapUsedBytes
        )
    }

    private enum Owner { case simulator, vm, run }

    /// The nearest ancestor (or `process` itself) that is a simulator, a VM or a run; else its group leader's, so a
    /// helper reparented to launchd still counts for its run.
    private static func owner(of process: Process, in byPid: [Int32: Process], runs: Set<Int32>) -> Owner? {
        func ancestor(from start: Process) -> Owner? {
            var current = start, seen: Set<Int32> = []
            while seen.insert(current.pid).inserted {
                if current.name == simulatorName { return .simulator }
                if current.name == vmName { return .vm }
                if runs.contains(current.pid) { return .run }
                guard let parent = byPid[current.parent] else { return nil }
                current = parent
            }
            return nil
        }
        return ancestor(from: process) ?? byPid[process.group].flatMap(ancestor)
    }

    /// `1 run 7.0G, 2 simulators 1.0G, Browser 8.0G; available 6.0G, swap 2.0G` (groups without any are left out).
    var summary: String {
        let groups = [("run", runs), ("simulator", simulators), ("VM", vms)].filter { $0.1.count > 0 }
            .map { "\($1.count) \($0)\($1.count == 1 ? "" : "s") \(RunHistory.memory($1.bytes))" }
        let users = groups + others.map { "\($0.name) \(RunHistory.memory($0.bytes))" }
        let system = [("available", availableBytes), ("swap", swapUsedBytes)].compactMap { name, bytes in
            bytes.map { "\(name) \(RunHistory.memory($0))" }
        }
        return [users, system].filter { !$0.isEmpty }.map { $0.joined(separator: ", ") }.joined(separator: "; ")
    }
}
