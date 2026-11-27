import Darwin
import Foundation
import Slots
import Testing

/// An agent's tool timeout kills a queued `xcslot run`; its retry keeps the first attempt's place (#1008).
@Suite(.serialized, .timeLimit(.minutes(1)))
struct AbandonedWaitCLITests {
    @Test(arguments: [SIGTERM, SIGKILL])
    func aKilledAndRetriedWaiterStaysAheadOfLaterWork(_ sig: Int32) async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--label", "holder", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let first = try box.launch(["run", "--label", "retried", "--"] + box.marker("retried"))
        #expect(await eventually { first.stderr.contains("waiting for xcode") })
        let firstTicket = try #require(try box.store.snapshot().pools.first?.waiting.first)
        let later = try box.launch(["run", "--label", "later", "--"] + box.marker("later"))
        #expect(await eventually { later.stderr.contains("waiting for xcode") })
        first.signal(sig)
        #expect(await first.wait() == 128 + sig)
        let retry = try box.launch(["run", "--label", "retried", "--"] + box.marker("retried"))
        #expect(await eventually { retry.stderr.contains("waiting for xcode") })
        let waiting = try #require(try box.store.snapshot().pools.first?.waiting)
        #expect(waiting.map(\.label) == ["retried", "later"])
        #expect(waiting.first?.enqueuedAt == firstTicket.enqueuedAt)
        #expect(waiting.first?.orderSeq == firstTicket.seq)
        #expect(retry.stderr.contains("1st in line"))
        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(await retry.wait() == 0)
        #expect(await later.wait() == 0)
        #expect(box.orderLines() == ["h-start", "h-end", "retried", "later"])
    }

    @Test func theFirstWaitLineIsFollowedByWhatToDoOnce() async throws {
        let box = try CLISandbox(budget: 2)
        let a = try box.launch(["run", "--"] + box.blocker("a"))
        #expect(await eventually { box.orderLines().contains("a-start") })
        let b = try box.launch(["run", "--"] + box.blocker("b"))
        #expect(await eventually { box.orderLines().contains("b-start") })
        let waiter = try box.launch(["run", "--weight", "2", "--"] + box.marker("w"))
        func lines() -> [String] { waiter.stderr.split(separator: "\n").map(String.init) }
        #expect(await eventually { lines().count >= 2 })
        #expect(lines().first?.hasPrefix("xcslot: waiting for xcode (2/2 used, 1st in line)") == true)
        #expect(lines().dropFirst().first == WaitMessage.queuedHint)
        box.go("a")
        #expect(await eventually { lines().filter { $0.hasPrefix("xcslot: waiting for") }.count == 2 })
        #expect(lines().filter { $0 == WaitMessage.queuedHint }.count == 1)
        box.go("b")
        #expect(await waiter.wait() == 0)
        #expect(await a.wait() == 0)
        #expect(await b.wait() == 0)
    }

    @Test func noHintWithoutWaiting() async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let (status, job) = try await box.run(["run", "--no-wait", "--", "true"])
        #expect(status == 75)
        #expect(!job.stderr.contains(WaitMessage.queuedHint))
        box.go("h")
        #expect(await holder.wait() == 0)
    }
}
