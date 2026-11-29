import Foundation
@testable import Slots
import SlotsClient
import Testing

/// `StoreSnapshot.Pool.memory` and `memoryHold`: which waiting tickets the memory gate alone holds (#696).
@Suite(.timeLimit(.minutes(1))) struct MemoryHoldTests {
    let now = AdmissionTests.now

    func pool(_ running: [Ticket], _ waiting: [Ticket], budget: Int, memory: MemoryPressure?) -> StoreSnapshot.Pool {
        var pool = StoreSnapshot.Pool(name: "xcode", budget: budget, running: running, waiting: waiting)
        pool.memory = memory
        return pool
    }

    @Test(arguments: [MemoryPressure.warn, .critical])
    func busyPoolHoldsTheFittingHead(_ level: MemoryPressure) {
        let running = AdmissionTests.ticket(1, admitted: -5), head = AdmissionTests.ticket(2), next = AdmissionTests.ticket(3)
        let pool = pool([running], [head, next], budget: 3, memory: level)
        #expect(pool.memoryHold(head, now: now) == level)
        #expect(pool.memoryHold(next, now: now) == level, "fits beside the head: held by memory too")
        #expect(pool.memoryHold(running, now: now) == nil, "running")
    }

    @Test func headThatDoesNotFitWaitsOnBudgetAndBackfillIsHeld() {
        let running = AdmissionTests.ticket(1, admitted: -5)
        let big = AdmissionTests.ticket(2, weight: 3), small = AdmissionTests.ticket(3)
        let pool = pool([running], [big, small], budget: 3, memory: .warn)
        #expect(pool.memoryHold(big, now: now) == nil)
        #expect(pool.memoryHold(small, now: now) == .warn)
    }

    /// The snapshot's order stands (ranked by predicted run, #752), not `seq`: the one that gets the free slot is held.
    @Test func followsTheSnapshotsOrderNotSeq() {
        let running = AdmissionTests.ticket(1, admitted: -5)
        let later = AdmissionTests.ticket(3), earlier = AdmissionTests.ticket(2)
        let pool = pool([running], [later, earlier], budget: 2, memory: .warn)
        #expect(pool.memoryHold(later, now: now) == .warn)
        #expect(pool.memoryHold(earlier, now: now) == nil, "behind the slot's taker: waits on the budget")
    }

    @Test func fullPoolWaitsOnBudget() {
        let running = AdmissionTests.ticket(1, admitted: -5), head = AdmissionTests.ticket(2)
        #expect(pool([running], [head], budget: 1, memory: .critical).memoryHold(head, now: now) == nil)
    }

    @Test func idlePoolAdmitsUnderPressure() {
        let head = AdmissionTests.ticket(1)
        #expect(pool([], [head], budget: 2, memory: .critical).memoryHold(head, now: now) == nil)
    }

    @Test(arguments: [MemoryPressure?.none, .normal])
    func noPressureHoldsNothing(_ level: MemoryPressure?) {
        let running = AdmissionTests.ticket(1, admitted: -5), head = AdmissionTests.ticket(2)
        #expect(pool([running], [head], budget: 3, memory: level).memoryHold(head, now: now) == nil)
    }

    @Test func decodesTolerantly() throws {
        let decoder = StoreCoding.decoder()
        let old = Data(#"{"name":"xcode","budget":2,"running":[],"waiting":[]}"#.utf8)
        #expect(try decoder.decode(StoreSnapshot.Pool.self, from: old).memory == nil)
        let unknown = Data(#"{"name":"xcode","budget":2,"running":[],"waiting":[],"memory":"dire"}"#.utf8)
        #expect(try decoder.decode(StoreSnapshot.Pool.self, from: unknown).memory == nil)
        let held = pool([], [], budget: 2, memory: .critical)
        #expect(try decoder.decode(StoreSnapshot.Pool.self, from: StoreCoding.encoder().encode(held)) == held)
    }

    @Test func snapshotReportsTheGatedPoolsLevel() throws {
        let root = TempRoot()
        let store = SlotStore(root: root.url)
        for pool in ["xcode", "vm", "tests"] {
            _ = try store.enqueue(pool: pool, weight: 1, identity: WorkspaceIdentity(project: "p", worktree: "/r"), label: "j", command: ["x"])
        }
        let levels = { (environment: [String: String]) in
            try Dictionary(uniqueKeysWithValues: store.snapshot(environment: environment) { 1 }.pools.map { ($0.name, $0.memory) })
        }
        #expect(try levels(["XCSLOT_MEMORY_PRESSURE": "warn"]) == ["xcode": .warn, "vm": .warn, "tests": nil])
        #expect(try levels([:]) == ["xcode": nil, "vm": nil, "tests": nil], "kernel normal")
        #expect(try store.snapshot(environment: [:]) { 4 }.pools.first { $0.name == "xcode" }?.memory == .critical)
        #expect(try levels(["XCSLOT_MEMORY_PRESSURE": "critical", "XCSLOT_MEMORY_GATE": "off"]) == ["xcode": nil, "vm": nil, "tests": nil])
        // One kernel read per snapshot: every gated pool sees the same level.
        var reads = 0, level: Int32 = 2
        let pools = try store.snapshot(environment: [:]) {
            reads += 1
            defer { level = 4 }
            return level
        }.pools
        #expect(reads == 1)
        #expect(pools.first { $0.name == "xcode" }?.memory == .warn && pools.first { $0.name == "vm" }?.memory == .warn)
    }

    @Test func gatingLevelIsNilWhenNormal() {
        #expect(MemoryGate.gatingLevel(pool: "xcode", environment: ["XCSLOT_MEMORY_PRESSURE": "warn"]) == .warn)
        #expect(MemoryGate.gatingLevel(pool: "xcode", environment: ["XCSLOT_MEMORY_PRESSURE": "normal"]) == nil)
        #expect(MemoryGate.gatingLevel(pool: "tests", environment: ["XCSLOT_MEMORY_PRESSURE": "critical"]) == nil)
    }
}
