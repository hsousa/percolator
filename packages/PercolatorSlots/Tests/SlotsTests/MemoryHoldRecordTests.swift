import Foundation
@testable import Slots
import Testing

/// What a run's history record says about its time held for memory (#1738).
@Suite(.timeLimit(.minutes(1))) struct MemoryHoldRecordTests {
    let start = ContinuousClock.now
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let gib: UInt64 = 1 << 30

    func usage(_ level: MemoryPressure) -> MemoryUsage {
        MemoryUsage(level: level, processes: [], runs: [])
    }

    func record(_ hold: MemoryHold?) -> RunRecord {
        RunRecord(
            pool: "xcode", seq: 1, pid: 42, label: "build", command: "c", project: "p", worktree: "/w/p", weight: 1, budget: 3,
            usedAtAdmission: 0, jobs: 1, cores: 18, enqueuedAt: now, admittedAt: now, endedAt: now, exit: 0, cpuSeconds: nil,
            peakMemoryBytes: nil, memoryHold: hold
        )
    }

    // MARK: - Timer

    /// `#expect` takes no mutating call on a value.
    final class Timer {
        private var timer = MemoryHoldTimer()
        var hold: MemoryHold? { timer.hold }
        func attempt(heldAt level: MemoryPressure?, now: ContinuousClock.Instant) -> Bool { timer.attempt(heldAt: level, now: now) }
        func sample(_ usage: MemoryUsage) { timer.sample(usage) }
    }

    @Test func neverHeldIsNil() {
        let timer = Timer()
        #expect(!timer.attempt(heldAt: nil, now: start))
        #expect(!timer.attempt(heldAt: nil, now: start + .seconds(5)))
        #expect(timer.hold == nil)
    }

    @Test func timeCountsForTheLevelOfTheAttemptThatBeganIt() {
        let timer = Timer()
        #expect(timer.attempt(heldAt: .warn, now: start), "first hold: sample")
        timer.sample(usage(.warn))
        #expect(!timer.attempt(heldAt: .warn, now: start + .seconds(2)))
        #expect(timer.attempt(heldAt: .critical, now: start + .seconds(5)), "a higher level: sample again")
        timer.sample(usage(.critical))
        #expect(!timer.attempt(heldAt: .warn, now: start + .seconds(6)), "falling keeps the worst sample")
        #expect(!timer.attempt(heldAt: .critical, now: start + .seconds(8)))
        #expect(!timer.attempt(heldAt: nil, now: start + .milliseconds(8500)))
        #expect(timer.hold == MemoryHold(warnSeconds: 7, criticalSeconds: 1.5, usage: usage(.critical)))
        #expect(timer.hold?.seconds == 8.5)
    }

    /// A budget, folder or device wait between two holds is not time held for memory.
    @Test func otherWaitsBetweenHoldsDoNotCount() {
        let timer = Timer()
        _ = timer.attempt(heldAt: .warn, now: start)
        timer.sample(usage(.warn))
        _ = timer.attempt(heldAt: nil, now: start + .seconds(3))
        #expect(!timer.attempt(heldAt: .warn, now: start + .seconds(100)))
        _ = timer.attempt(heldAt: nil, now: start + .seconds(104))
        #expect(timer.hold?.warnSeconds == 7 && timer.hold?.criticalSeconds == 0)
    }

    // MARK: - Usage

    func process(_ pid: Int32, parent: Int32 = 1, group: Int32? = nil, _ name: String, _ bytes: UInt64?) -> MemoryUsage.Process {
        .init(pid: pid, parent: parent, group: group ?? pid, name: name, bytes: bytes)
    }

    @Test func eachProcessCountsInOneGroup() {
        let usage = MemoryUsage(level: .warn, processes: [
            process(10, "xcslot", 1),
            process(11, parent: 10, "swift-build", 10),
            process(12, parent: 11, "xcslot", 2),  // nested run (another pool): its tree counts once
            process(13, parent: 12, "swift-frontend", 20),
            process(14, parent: 1, group: 11, "orphan", 5),  // reparented, still in the run's process group
            process(20, parent: 11, "launchd_sim", 100),  // a simulator a run booted is a simulator
            process(21, parent: 20, "SpringBoard", 200),
            process(22, "launchd_sim", 50),
            process(30, parent: 11, "com.apple.Virtualization.VirtualMachine", 1000),
            process(40, "Browser", 7),
            process(41, parent: 40, "Helper", 30),
            process(42, parent: 40, "Helper", 30),
            process(50, "root-daemon", nil),
        ], runs: [10, 12], availableBytes: 9, swapUsedBytes: 8)
        #expect(usage.runs == .init(count: 2, bytes: 38))
        #expect(usage.simulators == .init(count: 2, bytes: 350))
        #expect(usage.vms == .init(count: 1, bytes: 1000))
        #expect(usage.others == [.init(name: "Helper", bytes: 60), .init(name: "Browser", bytes: 7)])
        #expect(usage.unreadable == 1)
        #expect(usage.level == .warn && usage.availableBytes == 9 && usage.swapUsedBytes == 8)
    }

    @Test func keepsTheLargestOthersTiesByNameAndCapsNames() {
        let long = String(repeating: "n", count: 200)
        let processes = (1...8).map { process(Int32($0 + 100), "p\($0)", UInt64($0 / 2)) } + [process(200, long, 99)]
        let usage = MemoryUsage(level: .critical, processes: processes, runs: [])
        #expect(usage.others.map(\.name) == [String(long.prefix(MemoryUsage.maxName)), "p8", "p6", "p7", "p4"])
    }

    /// Pids read while processes come and go can form a loop.
    @Test func aParentLoopEnds() {
        let usage = MemoryUsage(level: .warn, processes: [process(5, parent: 6, "a", 1), process(6, parent: 5, "b", 2)], runs: [9])
        #expect(usage.others.map(\.name) == ["b", "a"])
        #expect(usage.runs == .init(count: 1, bytes: 0))
    }

    // MARK: - Record

    @Test func recordRoundTripsAndOlderOnesDecode() throws {
        var held = MemoryHold(warnSeconds: 2, criticalSeconds: 1, usage: usage(.critical))
        held.usage?.others = [.init(name: "Browser", bytes: 7)]
        let data = try StoreCoding.encoder().encode(record(held))
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: data).memoryHold == held)
        let bare = try StoreCoding.encoder().encode(record(nil))
        #expect(!String(decoding: bare, as: UTF8.self).contains("memoryHold"))
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: bare).memoryHold == nil)
    }

    /// A newer or damaged hold never costs the record, nor its usage the seconds.
    @Test(arguments: [
        (#""x""#, nil),
        (#"{"warnSeconds":3,"later":1}"#, MemoryHold(warnSeconds: 3)),
        (#"{"warnSeconds":"x","criticalSeconds":4,"usage":{"level":"dire"}}"#, MemoryHold(criticalSeconds: 4)),
    ] as [(String, MemoryHold?)])
    func decodesTolerantly(_ json: String, _ expected: MemoryHold?) throws {
        let line = #"{"pool":"xcode","seq":1,"endedAt":"2027-01-15T08:00:00.000Z","memoryHold":"# + json + "}"
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: Data(line.utf8)).memoryHold == expected)
    }

    @Test func historyListsTheHoldUnderItsRow() throws {
        let usage = MemoryUsage(
            level: .critical, runs: .init(count: 1, bytes: 7 * gib), simulators: .init(count: 2, bytes: gib), vms: .init(count: 0, bytes: 0),
            others: [.init(name: "Browser", bytes: 8 * gib)], unreadable: 3, availableBytes: 6 * gib, swapUsedBytes: 2 * gib
        )
        func lines(_ hold: MemoryHold?) -> [String] { RunHistory.table([record(hold)]).split(separator: "\n").dropFirst(2).map(String.init) }
        #expect(lines(MemoryHold(warnSeconds: 240, criticalSeconds: 60, usage: usage)) == [
            "  held for memory 5m00s (warn 4m00s, critical 1m00s): 1 run 7.0G, 2 simulators 1.0G, Browser 8.0G; available 6.0G, swap 2.0G",
        ])
        #expect(lines(MemoryHold(warnSeconds: 30)) == ["  held for memory 30s (warn 30s)"])
        #expect(lines(nil).isEmpty)
    }

    /// Five days of records stay readable: the prune leaves room before the next one and under the read limit.
    @Test func retentionFitsItsLimits() {
        #expect(RunHistory.maxRecords == 5000)
        #expect(RunHistory.maxRecords * 1100 < RunHistory.pruneBytes)
        #expect(RunHistory.pruneBytes < RunHistory.maxBytes * 3 / 4 + 1)
    }
}
