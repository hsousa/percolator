import Foundation
import Slots
import Testing

/// Wait lines are change-driven: printed on entry and when holders, position or usage change, never for age alone.
@Suite(.timeLimit(.minutes(1))) struct WaitReporterTests {
    let start = Date(timeIntervalSince1970: 2_000_000)

    func holder(_ seq: UInt64, weight: Int = 1, admitted: Date) -> Ticket {
        Ticket(
            seq: seq, pid: 1, pool: "xcode", weight: weight, project: "p", worktree: "/w/\(seq)", label: "l\(seq)", command: "c",
            enqueuedAt: admitted, admittedAt: admitted
        )
    }

    @Test func printsOnEntryOnly() {
        var reporter = WaitReporter(pool: "xcode")
        let result = AdmissionResult.waiting(position: 1, used: 2, budget: 2, holders: [holder(1, admitted: start), holder(2, admitted: start)])
        let first = reporter.line(for: result, now: start)
        #expect(first?.hasPrefix("xcslot: waiting for xcode (2/2 used, 1st in line)") == true)
        #expect(reporter.line(for: result, now: start.addingTimeInterval(5)) == nil)
        #expect(reporter.line(for: result, now: start.addingTimeInterval(600)) == nil)
    }

    @Test func printsAgainWhenHoldersChange() {
        var reporter = WaitReporter(pool: "xcode")
        let both = AdmissionResult.waiting(position: 1, used: 2, budget: 2, holders: [holder(1, admitted: start), holder(2, admitted: start)])
        #expect(reporter.line(for: both, now: start) != nil)
        let swapped = AdmissionResult.waiting(position: 1, used: 2, budget: 2, holders: [holder(2, admitted: start), holder(3, admitted: start)])
        #expect(reporter.line(for: swapped, now: start) != nil)
        #expect(reporter.line(for: swapped, now: start) == nil)
    }

    @Test func printsAgainWhenPositionOrUsedChanges() {
        var reporter = WaitReporter(pool: "xcode")
        let holders = [holder(1, weight: 2, admitted: start)]
        #expect(reporter.line(for: .waiting(position: 3, used: 2, budget: 2, holders: holders), now: start) != nil)
        #expect(reporter.line(for: .waiting(position: 2, used: 2, budget: 2, holders: holders), now: start) != nil)
        #expect(reporter.line(for: .waiting(position: 2, used: 1, budget: 2, holders: holders), now: start) != nil)
        #expect(reporter.line(for: .waiting(position: 2, used: 1, budget: 2, holders: holders), now: start) == nil)
    }

    @Test func printsAgainWhenTheReasonOrLevelChanges() {
        var reporter = WaitReporter(pool: "xcode")
        let holders = [holder(1, admitted: start)]
        #expect(reporter.line(for: .waiting(position: 1, used: 1, budget: 1, holders: holders), now: start) != nil)
        let warn = AdmissionResult.waitingForMemory(level: .warn, used: 1, budget: 1, holders: holders)
        #expect(reporter.line(for: warn, now: start)?.hasPrefix("xcslot: waiting for memory (pressure warn, xcode 1/1 used)") == true)
        #expect(reporter.line(for: warn, now: start.addingTimeInterval(5)) == nil)
        #expect(reporter.line(for: .waitingForMemory(level: .critical, used: 1, budget: 1, holders: holders), now: start) != nil)
        #expect(reporter.line(for: .waiting(position: 1, used: 1, budget: 1, holders: holders), now: start) != nil)
    }

    @Test func admittedNeverPrints() {
        var reporter = WaitReporter(pool: "xcode")
        #expect(reporter.line(for: .admitted, now: start) == nil)
    }
}
