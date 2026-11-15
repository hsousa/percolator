import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct AdmissionTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func ticket(_ seq: UInt64, weight: Int = 1, worktree: String = "/r/main", admitted: Double? = nil) -> Ticket {
        Ticket(
            seq: seq, pid: 100 + Int32(seq), pool: "xcode", weight: weight, project: "p", worktree: worktree, label: "t\(seq)",
            command: "cmd", enqueuedAt: now.addingTimeInterval(-100 + Double(seq)),
            admittedAt: admitted.map { now.addingTimeInterval($0) }
        )
    }

    @Test func fifoAdmitsHeadOnly() {
        let a = Self.ticket(1), b = Self.ticket(2), c = Self.ticket(3)
        let live = [a, b, c]
        #expect(Admission.decide(own: a, live: live, budget: 1, priority: nil, now: Self.now) == .admitted)
        #expect(Admission.decide(own: b, live: live, budget: 1, priority: nil, now: Self.now) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        #expect(Admission.decide(own: c, live: live, budget: 1, priority: nil, now: Self.now) == .waiting(position: 3, used: 0, budget: 1, holders: []))
        // Once the head runs, the next is head; budget 1 is full.
        let running = Self.ticket(1, admitted: -5)
        #expect(Admission.decide(own: b, live: [running, b, c], budget: 1, priority: nil, now: Self.now)
            == .waiting(position: 1, used: 1, budget: 1, holders: [running]))
        #expect(Admission.decide(own: b, live: [running, b, c], budget: 2, priority: nil, now: Self.now) == .admitted)
    }

    @Test func headOfLineBlocksSmallerJobs() {
        let running = Self.ticket(1, admitted: -5)
        let big = Self.ticket(2, weight: 2), small = Self.ticket(3)
        let live = [running, big, small]
        #expect(Admission.decide(own: big, live: live, budget: 2, priority: nil, now: Self.now)
            == .waiting(position: 1, used: 1, budget: 2, holders: [running]))
        #expect(Admission.decide(own: small, live: live, budget: 2, priority: nil, now: Self.now)
            == .waiting(position: 2, used: 1, budget: 2, holders: [running]))
    }

    @Test func overweightRunsAloneWhenEmpty() {
        let big = Self.ticket(1, weight: 5)
        #expect(Admission.decide(own: big, live: [big], budget: 2, priority: nil, now: Self.now) == .admitted)
    }

    @Test func overweightWaitsWhileAnythingRuns() {
        let running = Self.ticket(1, admitted: -1)
        let big = Self.ticket(2, weight: 5)
        #expect(Admission.decide(own: big, live: [running, big], budget: 4, priority: nil, now: Self.now)
            == .waiting(position: 1, used: 1, budget: 4, holders: [running]))
        // And everything behind it waits too, though it would fit.
        let small = Self.ticket(3)
        #expect(Admission.decide(own: small, live: [running, big, small], budget: 4, priority: nil, now: Self.now)
            == .waiting(position: 2, used: 1, budget: 4, holders: [running]))
    }

    @Test func priorityMovesWorktreeToFront() {
        let a = Self.ticket(1, worktree: "/r/a"), b = Self.ticket(2, worktree: "/r/b"), c = Self.ticket(3, worktree: "/r/b/sub")
        let priority = Priority(worktree: "/r/b", until: Self.now.addingTimeInterval(60))
        #expect(Admission.order([a, b, c], priority: priority, now: Self.now).map(\.seq) == [2, 3, 1])
        #expect(Admission.decide(own: b, live: [a, b, c], budget: 1, priority: priority, now: Self.now) == .admitted)
        #expect(Admission.decide(own: a, live: [a, b, c], budget: 1, priority: priority, now: Self.now)
            == .waiting(position: 3, used: 0, budget: 1, holders: []))
    }

    @Test func priorityLeavesExcludedNestedWorktreesInLine() {
        let other = Self.ticket(1, worktree: "/z"), nested = Self.ticket(2, worktree: "/r/.wt/x/App")
        let root = Self.ticket(3, worktree: "/r/App"), nestedSibling = Self.ticket(4, worktree: "/r/.wt/xy")
        let priority = Priority(worktree: "/r", until: Self.now.addingTimeInterval(60), exclude: ["/r/.wt/x"])
        #expect(Admission.order([other, nested, root, nestedSibling], priority: priority, now: Self.now).map(\.seq) == [3, 4, 1, 2])
        // An empty exclude is no exclude (nothing written for it).
        #expect(Priority(worktree: "/r", until: Self.now, exclude: []).exclude == nil)
    }

    @Test func expiredPriorityIgnored() {
        let a = Self.ticket(1, worktree: "/r/a"), b = Self.ticket(2, worktree: "/r/b")
        let expired = Priority(worktree: "/r/b", until: Self.now)
        #expect(Admission.order([b, a], priority: expired, now: Self.now).map(\.seq) == [1, 2])
        #expect(Admission.decide(own: a, live: [a, b], budget: 1, priority: expired, now: Self.now) == .admitted)
    }

    @Test func priorityMatchesSubpaths() {
        let exact = Self.ticket(1, worktree: "/a/wt"), sibling = Self.ticket(2, worktree: "/a/wt2"), inner = Self.ticket(3, worktree: "/a/wt/x")
        let other = Self.ticket(0, worktree: "/z")
        for root in ["/a/wt", "/a/wt/"] {
            let priority = Priority(worktree: root, until: Self.now.addingTimeInterval(1))
            #expect(Admission.order([other, sibling, inner, exact], priority: priority, now: Self.now).map(\.seq) == [1, 3, 0, 2])
        }
        #expect(!Ticket.path("/a/wt", isInside: ""))
        #expect(!Ticket.path("", isInside: "/a"))
    }

    @Test func holdersSortedByAdmission() {
        let first = Self.ticket(3, admitted: -30), second = Self.ticket(1, admitted: -20), third = Self.ticket(2, admitted: -10)
        let own = Self.ticket(4)
        #expect(Admission.decide(own: own, live: [third, own, first, second], budget: 3, priority: nil, now: Self.now)
            == .waiting(position: 1, used: 3, budget: 3, holders: [first, second, third]))
    }

    @Test func ownTicketInLiveIsNotCountedTwice() {
        let own = Self.ticket(1, weight: 2)
        #expect(Admission.decide(own: own, live: [own, own], budget: 2, priority: nil, now: Self.now) == .admitted)
    }

    @Test func alreadyAdmittedStaysAdmitted() {
        let own = Self.ticket(1, admitted: -1)
        let other = Self.ticket(0, admitted: -2)
        #expect(Admission.decide(own: own, live: [other, own], budget: 1, priority: nil, now: Self.now) == .admitted)
    }

    @Test func budgetBelowOneClampsToOne() {
        let a = Self.ticket(1), b = Self.ticket(2)
        #expect(Admission.decide(own: a, live: [a, b], budget: 0, priority: nil, now: Self.now) == .admitted)
        let running = Self.ticket(0, admitted: -1)
        #expect(Admission.decide(own: a, live: [running, a], budget: -3, priority: nil, now: Self.now)
            == .waiting(position: 1, used: 1, budget: 1, holders: [running]))
    }

    // MARK: - Memory gate (#685)

    @Test(arguments: [MemoryPressure.warn, .critical])
    func pressureHoldsAFittingHeadWhileAnythingRuns(_ level: MemoryPressure) {
        let running = Self.ticket(1, admitted: -5), head = Self.ticket(2)
        #expect(Admission.decide(own: head, live: [running, head], budget: 3, priority: nil, now: Self.now, memory: level)
            == .waitingForMemory(level: level, used: 1, budget: 3, holders: [running]))
    }

    @Test(arguments: [MemoryPressure.warn, .critical])
    func pressureAdmitsIntoAnEmptyPool(_ level: MemoryPressure) {
        let head = Self.ticket(1), behind = Self.ticket(2)
        #expect(Admission.decide(own: head, live: [head, behind], budget: 3, priority: nil, now: Self.now, memory: level) == .admitted)
        let big = Self.ticket(3, weight: 5)
        #expect(Admission.decide(own: big, live: [big], budget: 2, priority: nil, now: Self.now, memory: level) == .admitted)
    }

    @Test func pressureLeavesTicketsBehindTheHeadWaitingInLine() {
        let running = Self.ticket(1, admitted: -5), head = Self.ticket(2), behind = Self.ticket(3)
        #expect(Admission.decide(own: behind, live: [running, head, behind], budget: 3, priority: nil, now: Self.now, memory: .warn)
            == .waiting(position: 2, used: 1, budget: 3, holders: [running]))
    }

    @Test func pressureNeverMasksAHeadThatDoesNotFit() {
        let running = Self.ticket(1, admitted: -5), big = Self.ticket(2, weight: 3)
        #expect(Admission.decide(own: big, live: [running, big], budget: 3, priority: nil, now: Self.now, memory: .critical)
            == .waiting(position: 1, used: 1, budget: 3, holders: [running]))
    }

    @Test func normalPressureAndAdmittedTicketsUngated() {
        let running = Self.ticket(1, admitted: -5), head = Self.ticket(2)
        #expect(Admission.decide(own: head, live: [running, head], budget: 3, priority: nil, now: Self.now, memory: .normal) == .admitted)
        let admitted = Self.ticket(3, admitted: -1)
        #expect(Admission.decide(own: admitted, live: [running, admitted], budget: 3, priority: nil, now: Self.now, memory: .critical)
            == .admitted)
    }
}
