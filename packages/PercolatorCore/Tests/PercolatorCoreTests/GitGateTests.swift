import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// Answers every command at once without spawning anything.
private struct InstantRunner: CommandRunning {
    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        CommandResult(status: 0, stdout: "", stderr: "")
    }
}

/// #728: viewed sessions' git goes ahead of background refreshes waiting for the same gate.
@Suite(.timeLimit(.minutes(1))) struct GitGateTests {
    @Test func aFreedSlotGoesToTheOldestViewedWaiterFirst() async throws {
        let gate = GitGate(limit: 1)
        try await gate.acquire()
        let order = Mutex<[String]>([])
        var tasks: [Task<Void, any Error>] = []
        for (name, lane) in [("background 1", GitGate.Lane.background), ("background 2", .background), ("viewed 1", .viewed), ("viewed 2", .viewed)] {
            let queued = tasks.count + 1
            tasks.append(Task {
                try await gate.acquire(lane: lane)
                order.withLock { $0.append(name) }
                await gate.release()
            })
            #expect(await waitFor { await gate.waitingLanes().count == queued })
        }
        await gate.release()
        for task in tasks { try await task.value }
        #expect(order.withLock { $0 } == ["viewed 1", "viewed 2", "background 1", "background 2"])
    }

    @Test func aCancelledViewedWaiterLeaksNoSlot() async throws {
        let gate = GitGate(limit: 1)
        try await gate.acquire()
        let viewed = Task { try await gate.acquire(lane: .viewed) }
        let background = Task { try await gate.acquire(lane: .background) }
        #expect(await waitFor { await gate.waitingLanes() == [.viewed, .background] })
        viewed.cancel()
        await #expect(throws: CancellationError.self) { try await viewed.value }
        await gate.release()
        try await background.value // the slot passed over the cancelled viewed waiter
        #expect(await gate.waitingLanes().isEmpty)
    }

    /// A waiter following a lane reference is let in by the lane it has when a slot frees: a session that becomes viewed
    /// while its refresh already waits goes ahead of older background waiters (review of #728).
    @Test func aWaiterWhoseLaneTurnsViewedGoesFirst() async throws {
        let gate = GitGate(limit: 1)
        try await gate.acquire()
        let order = Mutex<[String]>([])
        let selected = GitGate.LaneRef(.background)
        var tasks: [Task<Void, any Error>] = []
        for (name, lane) in [("other 1", GitGate.LaneRef(.background)), ("other 2", .init(.background)), ("selected", selected)] {
            let queued = tasks.count + 1
            tasks.append(Task {
                try await gate.acquire(following: lane)
                order.withLock { $0.append(name) }
                await gate.release()
            })
            #expect(await waitFor { await gate.waitingLanes().count == queued })
        }
        selected.set(.viewed)
        #expect(await gate.waitingLanes() == [.viewed, .background, .background])
        await gate.release()
        for task in tasks { try await task.value }
        #expect(order.withLock { $0 } == ["selected", "other 1", "other 2"])
    }

    @Test func aGatedRunFollowsTheLaneReferenceOfItsTask() async throws {
        let gate = GitGate(limit: 1)
        try await gate.acquire()
        let runner = PercolatorCore.GatedRunner(base: InstantRunner(), gate: gate)
        let lane = GitGate.LaneRef(.background)
        let run = Task {
            try await GitGate.$laneRef.withValue(lane) {
                _ = try await runner.run(URL(fileURLWithPath: "/usr/bin/true"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil)
            }
        }
        #expect(await waitFor { await gate.waitingLanes() == [.background] })
        lane.set(.viewed)
        #expect(await gate.waitingLanes() == [.viewed])
        await gate.release()
        try await run.value
    }

    @Test func aGatedRunTakesTheLaneOfItsTask() async throws {
        let gate = GitGate(limit: 1)
        try await gate.acquire()
        let runner = PercolatorCore.GatedRunner(base: InstantRunner(), gate: gate)
        let url = URL(fileURLWithPath: "/usr/bin/true")
        let viewed = Task {
            try await GitGate.$lane.withValue(.viewed) {
                _ = try await runner.run(url, arguments: [], currentDirectory: nil, environment: nil, timeout: nil)
            }
        }
        #expect(await waitFor { await gate.waitingLanes() == [.viewed] })
        let plain = Task { _ = try await runner.run(url, arguments: [], currentDirectory: nil, environment: nil, timeout: nil) }
        #expect(await waitFor { await gate.waitingLanes() == [.viewed, .background] })
        await gate.release()
        try await viewed.value
        try await plain.value
    }

    @Test func aRunnerWithAFixedLaneIgnoresItsTasksLane() async throws {
        let gate = GitGate(limit: 1)
        try await gate.acquire()
        let runner = PercolatorCore.GatedRunner(base: InstantRunner(), gate: gate, lane: .viewed)
        let run = Task {
            _ = try await runner.run(URL(fileURLWithPath: "/usr/bin/true"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil)
        }
        #expect(await waitFor { await gate.waitingLanes() == [.viewed] })
        await gate.release()
        try await run.value
    }

    /// #1153: a raw-bytes run takes a slot too and gives it back when the runner can't (a text-only runner throws).
    @Test func aRawRunHoldsASlotAndReleasesItOnFailure() async throws {
        let gate = GitGate(limit: 1)
        let runner = PercolatorCore.GatedRunner(base: InstantRunner(), gate: gate)
        await #expect(throws: CommandDataUnsupported.self) {
            _ = try await runner.runData(
                URL(fileURLWithPath: "/usr/bin/true"), arguments: [], currentDirectory: nil, environment: nil, timeout: nil, outputLimit: 1
            )
        }
        try await gate.acquire()
        await gate.release()
    }
}
