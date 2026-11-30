import Darwin
import Foundation
import SlotsClient
import Testing
@testable import PercolatorCore

/// An `xcslot` store a test fills by hand, read by the real bundled `xcslot` with pid liveness (like the Mac UI tests'
/// `enqueueSlot`: Core may not import the store's package). The file formats are xcslot's own, v1: `PercolatorSlots`
/// pins them; these are the minimum it reads.
struct FixtureSlotStore: Sendable {
    /// `XCSLOT_HOME`.
    let home: URL
    var root: URL { home.appending(path: "v1", directoryHint: .isDirectory) }

    init(home: URL) { self.home = home }

    /// The built `xcslot` (the manifest builds it beside the test bundle; the daemon never looks there on its own).
    static func binary(sourceLocation: SourceLocation = #_sourceLocation) throws -> URL {
        try #require(BundledExecutable.locate(XcslotHelper.name), "xcslot isn't built next to the test bundle", sourceLocation: sourceLocation)
    }

    /// What a daemon or monitor on this store is given: memory pressure pinned normal so kernel pressure during a loaded
    /// run never changes a snapshot.
    func environment(_ extra: [String: String] = [:]) -> [String: String] {
        CoverageEnvironment.adding(to: [
            "PATH": "/usr/bin:/bin", "XCSLOT_HOME": home.path, "PERCOLATOR_SLOTS_PID_LIVENESS": "1", "XCSLOT_MEMORY_PRESSURE": "normal",
        ].merging(extra) { $1 })
    }

    /// A fresh `xcslot status`.
    func status(_ extra: [String: String] = [:], sourceLocation: SourceLocation = #_sourceLocation) async throws -> SlotsStatus {
        let control = XcslotQueueControl(binary: try Self.binary())
        let output = try #require(
            await control.run(.status, environment: SlotMonitor.queueEnvironment(environment(extra))), sourceLocation: sourceLocation)
        guard case .status(let status) = SlotsWatchLine.decode(String(decoding: output, as: UTF8.self)) else {
            Issue.record("not a status document", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        return status
    }

    // MARK: Tickets

    struct Ticket: Sendable {
        let pool: String
        let seq: UInt64
        let file: URL
        var id: String { "\(pool):\(seq)" }

        func release() { try? FileManager.default.removeItem(at: file) }

        func admit(at date: Date = Date()) throws {
            var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            object["admittedAt"] = FixtureSlotStore.stamp(date)
            try FixtureSlotStore.write(object, to: file)
        }
    }

    /// Queues a job owned by `pid` (default: this process, so it lives as long as the test), waiting unless `admitted`.
    @discardableResult
    func enqueue(
        pool: String = "xcode", worktree: String, label: String = "build", project: String = "snout", command: String = "xcodebuild",
        pid: Int32 = getpid(), seq: UInt64? = nil, admitted: Bool = false
    ) throws -> Ticket {
        let poolDirectory = root.appending(path: "pools/\(pool)", directoryHint: .isDirectory)
        let tickets = poolDirectory.appending(path: "tickets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tickets, withIntermediateDirectories: true)
        // A pool without `.lock` reads empty (snapshots never create it).
        let lock = poolDirectory.appending(path: ".lock").path
        if !FileManager.default.fileExists(atPath: lock) { _ = FileManager.default.createFile(atPath: lock, contents: nil) }
        let counter = poolDirectory.appending(path: "seq")
        let last = (try? String(contentsOf: counter, encoding: .utf8)).flatMap { UInt64($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let number = seq ?? last + 1
        try Data("\(max(number, last))\n".utf8).write(to: counter, options: .atomic)
        let now = Date()
        var object: [String: Any] = [
            "formatVersion": 1, "seq": number, "pid": Int(pid), "pool": pool, "weight": 1, "project": project, "worktree": worktree,
            "label": label, "command": command, "enqueuedAt": Self.stamp(now),
        ]
        if admitted { object["admittedAt"] = Self.stamp(now) }
        let file = tickets.appending(path: "\(number)-\(pid).json")
        try Self.write(object, to: file)
        return Ticket(pool: pool, seq: number, file: file)
    }

    // MARK: Timelines

    /// A run's timeline directory (`live/<pool>-<seq>-<pid>`), alive while its `.lock` is held (until `close()`).
    struct Timeline {
        let directory: URL
        private var lock: Int32

        fileprivate init(directory: URL, lock: Int32) {
            self.directory = directory
            self.lock = lock
        }

        func append(lines: [String]) throws {
            let file = directory.appending(path: "output.0")
            if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(lines.map { $0 + "\n" }.joined().utf8))
        }

        /// The writer is gone: the timeline reads as ended. Idempotent.
        mutating func close() {
            guard lock >= 0 else { return }
            _ = flock(lock, LOCK_UN)
            _ = Darwin.close(lock)
            lock = -1
        }
    }

    func timeline(
        pool: String = "xcode", seq: UInt64, pid: Int32 = 4242, label: String = "test", command: String = "swift test",
        worktree: String = "/w"
    ) throws -> Timeline {
        let directory = root.appending(path: "live/\(pool)-\(seq)-\(pid)", directoryHint: .isDirectory)
        // Renamed into place once locked and described, as xcslot does: no follow ever sees it half made.
        let temp = home.appending(path: "tmp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = Darwin.open(temp.appending(path: ".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        try #require(lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0)
        try Self.write([
            "formatVersion": 1, "pool": pool, "seq": seq, "pid": Int(pid), "label": label, "command": command, "project": "snout",
            "worktree": worktree, "weight": 1, "enqueuedAt": Self.stamp(Date(timeIntervalSince1970: 5_000)),
        ], to: temp.appending(path: "meta.json"))
        for name in ["events.jsonl", "samples.jsonl"] { try Data().write(to: temp.appending(path: name)) }
        try FileManager.default.moveItem(at: temp, to: directory)
        return Timeline(directory: directory, lock: lock)
    }

    // MARK: Simulator registry

    struct Sim: Equatable {
        var udid: String
        var worktree: String
        var registeredAt = Date(timeIntervalSince1970: 1_800_000_000)
        var name: String?
        var lastUsed: Date?
    }

    /// Writes `sims.json` whole.
    func writeSims(_ sims: [Sim]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let entries = sims.map { sim in
            var object: [String: Any] = ["udid": sim.udid, "worktree": sim.worktree, "registeredAt": Self.stamp(sim.registeredAt)]
            object["name"] = sim.name
            object["lastUsed"] = sim.lastUsed.map(Self.stamp)
            return object
        }
        try JSONSerialization.data(withJSONObject: entries).write(to: root.appending(path: "sims.json"), options: .atomic)
    }

    /// The udids `sims.json` holds, in its order; empty when there is none.
    func simUDIDs() throws -> [String] {
        let file = root.appending(path: "sims.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let entries = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]]
        return (entries ?? []).compactMap { $0["udid"] as? String }
    }

    // MARK: -

    fileprivate static func stamp(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    fileprivate static func write(_ object: [String: Any], to file: URL) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: file, options: .atomic)
    }
}

extension SlotMonitor {
    /// A monitor on a fixture store, through the real `xcslot` unless a fake is given.
    init(
        store: FixtureSlotStore, sessions: StateStore, environment: [String: String] = [:], pollInterval: Duration = .seconds(2),
        clock: any Clock<Duration> = ContinuousClock(), watch: (any SlotStatusWatching)? = nil, control: (any SlotQueueControl)? = nil,
        timelineStream: (any SlotTimelineStreaming)? = nil, calls: (@Sendable () async -> [AgentCommandCalls])? = nil,
        processTree: @escaping @Sendable () -> ProcessTree = ProcessTree.live
    ) {
        let variables = store.environment(environment)
        let binary = BundledExecutable.locate(XcslotHelper.name)
        // Never silently a monitor without a queue: its empty answers would pass tests about an unreadable store.
        if binary == nil { Issue.record("xcslot isn't built next to the test bundle") }
        self.init(
            environment: { variables }, sessions: sessions, xcslot: binary,
            pollInterval: pollInterval, clock: clock, watch: watch, control: control, timelineStream: timelineStream,
            calls: calls, processTree: processTree)
    }
}
