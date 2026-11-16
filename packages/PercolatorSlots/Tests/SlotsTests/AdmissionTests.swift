import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct AdmissionTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    /// Enqueued `waited` seconds ago (default `100 − seq`: well under `Admission.agingThreshold`).
    static func ticket(
        _ seq: UInt64, weight: Int = 1, worktree: String = "/r/main", admitted: Double? = nil, waited: Double? = nil,
        ratioOrder: Bool? = true
    ) -> Ticket {
        Ticket(
            seq: seq, pid: 100 + Int32(seq), pool: "xcode", weight: weight, project: "p", worktree: worktree, label: "t\(seq)",
            command: "cmd", enqueuedAt: now.addingTimeInterval(-(waited ?? 100 - Double(seq))),
            admittedAt: admitted.map { now.addingTimeInterval($0) }, ratioOrder: ratioOrder
        )
    }

    static func decide(_ own: Ticket, _ live: [Ticket], budget: Int, priority: Priority? = nil, memory: MemoryPressure = .normal)
        -> AdmissionResult {
        Admission.decide(own: own, live: live, budget: budget, priority: priority, now: now, memory: memory)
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

    // MARK: - Backfill (#688)

    @Test func smallerJobBackfillsPastABlockedHead() {
        let running = Self.ticket(1, admitted: -5)
        let big = Self.ticket(2, weight: 2), small = Self.ticket(3)
        let live = [running, big, small]
        #expect(Self.decide(big, live, budget: 2) == .waiting(position: 1, used: 1, budget: 2, holders: [running]))
        #expect(Self.decide(small, live, budget: 2) == .admitted)
    }

    @Test func backfillersTakeFreeCapacityInLineOrder() {
        let running = Self.ticket(1, weight: 2, admitted: -5)
        let big = Self.ticket(2, weight: 3), first = Self.ticket(3), second = Self.ticket(4), third = Self.ticket(5)
        let live = [running, big, first, second, third]
        // Budget 4, used 2: two weight-1 tickets fit; the third is reserved out by the two ahead of it.
        #expect(Self.decide(first, live, budget: 4) == .admitted)
        #expect(Self.decide(second, live, budget: 4) == .admitted)
        #expect(Self.decide(third, live, budget: 4) == .waiting(position: 4, used: 2, budget: 4, holders: [running]))
        // A later ticket that fits never takes capacity a fitting one ahead of it would use.
        let heavy = Self.ticket(3, weight: 2), light = Self.ticket(4)
        #expect(Self.decide(light, [running, big, heavy, light], budget: 4)
            == .waiting(position: 3, used: 2, budget: 4, holders: [running]))
        #expect(Self.decide(heavy, [running, big, heavy, light], budget: 4) == .admitted)
    }

    @Test func agedHeadStopsBackfill() {
        let running = Self.ticket(1, admitted: -5)
        let big = Self.ticket(2, weight: 2, waited: Admission.agingThreshold), small = Self.ticket(3)
        #expect(Self.decide(small, [running, big, small], budget: 2) == .waiting(position: 2, used: 1, budget: 2, holders: [running]))
        // Just under the threshold it still backfills.
        let young = Self.ticket(2, weight: 2, waited: Admission.agingThreshold - 1)
        #expect(Self.decide(small, [running, young, small], budget: 2) == .admitted)
    }

    @Test func agedTicketMidLineStopsOnlyTicketsBehindIt() {
        let running = Self.ticket(1, weight: 2, admitted: -5)
        let head = Self.ticket(2, weight: 4), early = Self.ticket(3)
        let aged = Self.ticket(4, weight: 3, waited: Admission.agingThreshold + 60), late = Self.ticket(5)
        let live = [running, head, early, aged, late]
        #expect(Self.decide(early, live, budget: 4) == .admitted)
        #expect(Self.decide(late, live, budget: 4) == .waiting(position: 4, used: 2, budget: 4, holders: [running]))
    }

    @Test func ticketWithoutEnqueuedAtCountsAsAged() throws {
        let running = Self.ticket(1, admitted: -5), small = Self.ticket(3)
        let json = Data(#"{"seq":2,"pid":102,"pool":"xcode","weight":2}"#.utf8)
        let legacy = try JSONDecoder().decode(Ticket.self, from: json)
        #expect(Self.decide(small, [running, legacy, small], budget: 2) == .waiting(position: 2, used: 1, budget: 2, holders: [running]))
    }

    @Test func backfillFollowsPriorityOrder() {
        let running = Self.ticket(1, admitted: -5)
        let big = Self.ticket(2, weight: 2, worktree: "/r/b"), other = Self.ticket(3, worktree: "/r/a"), mine = Self.ticket(4, worktree: "/r/b")
        let priority = Priority(worktree: "/r/b", until: Self.now.addingTimeInterval(60))
        let live = [running, big, other, mine]
        // Line: big (priority, blocked), mine (priority), other. Budget 2, used 1: one slot, mine first.
        #expect(Self.decide(mine, live, budget: 2, priority: priority) == .admitted)
        #expect(Self.decide(other, live, budget: 2, priority: priority) == .waiting(position: 3, used: 1, budget: 2, holders: [running]))
    }

    @Test func overweightHeadOnAnEmptyPoolReservesEverything() {
        let big = Self.ticket(1, weight: 5), small = Self.ticket(2)
        #expect(Self.decide(big, [big, small], budget: 2) == .admitted)
        #expect(Self.decide(small, [big, small], budget: 2) == .waiting(position: 2, used: 0, budget: 2, holders: []))
    }

    @Test func pressureHoldsABackfiller() {
        let running = Self.ticket(1, admitted: -5), big = Self.ticket(2, weight: 2), small = Self.ticket(3)
        #expect(Self.decide(small, [running, big, small], budget: 2, memory: .warn)
            == .waitingForMemory(level: .warn, used: 1, budget: 2, holders: [running]))
    }

    @Test func passedHeadReportsBackfilledHolders() {
        let running = Self.ticket(1, admitted: -5), big = Self.ticket(2, weight: 2), small = Self.ticket(3, admitted: -1)
        let result = Self.decide(big, [running, big, small], budget: 2)
        #expect(result == .waiting(position: 1, used: 2, budget: 2, holders: [running, small]))
        #expect(WaitMessage.render(pool: "xcode", result: result, now: Self.now)
            == #"xcslot: waiting for xcode (2/2 used, 1st in line): p/main "t1" <1m [1], p/main "t3" <1m [1]"#)
        var reporter = WaitReporter(pool: "xcode")
        #expect(reporter.line(for: Self.decide(big, [running, big], budget: 2), now: Self.now) != nil)
        #expect(reporter.line(for: result, now: Self.now) != nil)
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
        // A young overweight head lets fitting tickets backfill; an aged one holds them back.
        let small = Self.ticket(3)
        #expect(Self.decide(small, [running, big, small], budget: 4) == .admitted)
        let agedBig = Self.ticket(2, weight: 5, waited: Admission.agingThreshold)
        #expect(Self.decide(small, [running, agedBig, small], budget: 4) == .waiting(position: 2, used: 1, budget: 4, holders: [running]))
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

    // MARK: - Shortest predicted first (#752)

    /// History: label `t<seq>` ran `seconds[seq]`.
    static func prediction(_ seconds: [UInt64: TimeInterval], pool: String = "xcode") -> RunPrediction {
        RunPrediction(seconds.map { seq, run in
            RunRecord(
                pool: pool, seq: seq, pid: 1, label: "t\(seq)", command: "c", project: "p", worktree: "/w", weight: 1, budget: 3,
                usedAtAdmission: 0, jobs: 6, cores: 18, enqueuedAt: now.addingTimeInterval(-run), admittedAt: now.addingTimeInterval(-run),
                endedAt: now, exit: 0, cpuSeconds: nil, peakMemoryBytes: nil
            )
        })
    }

    @Test func shortTicketBehindALongOneAdmittedFirst() {
        let running = Self.ticket(1, admitted: -5), long = Self.ticket(2), short = Self.ticket(3)
        let predicted = Self.prediction([2: 720, 3: 120])
        let live = [running, long, short]
        #expect(Admission.order([long, short], priority: nil, now: Self.now, predicted: predicted).map(\.seq) == [3, 2])
        #expect(Admission.decide(own: short, live: live, budget: 2, priority: nil, now: Self.now, predicted: predicted) == .admitted)
        #expect(Admission.decide(own: long, live: live, budget: 2, priority: nil, now: Self.now, predicted: predicted)
            == .waiting(position: 2, used: 1, budget: 2, holders: [running]))
    }

    @Test func equalPredictionsKeepSeqOrder() {
        let a = Self.ticket(1), b = Self.ticket(2), c = Self.ticket(3)
        #expect(Admission.order([c, b, a], priority: nil, now: Self.now, predicted: Self.prediction([1: 60, 2: 60, 3: 60])).map(\.seq) == [1, 2, 3])
    }

    /// No history for the pool = FIFO, as before #752.
    @Test func noHistoryKeepsFIFO() {
        let a = Self.ticket(1), b = Self.ticket(2)
        #expect(Admission.order([b, a], priority: nil, now: Self.now, predicted: .none).map(\.seq) == [1, 2])
        #expect(Admission.order([b, a], priority: nil, now: Self.now, predicted: Self.prediction([1: 600], pool: "vm")).map(\.seq) == [1, 2])
    }

    /// Response ratio (wait + predicted) / predicted: a short ticket overtakes long ones only until they've waited long enough
    /// relative to their run, so nothing starves. The #752 case: a 12-min ticket that waited 25 min (ratio 3.08) loses to a
    /// 2-min one after 300 s (3.5), wins against it after 100 s (1.83).
    @Test func longWaitersEventuallyBeatShorterNewerOnes() {
        let long = Self.ticket(1, waited: 1500), predicted = Self.prediction([1: 720, 2: 120])
        let shortAfter300 = Self.ticket(2, waited: 300), shortAfter100 = Self.ticket(2, waited: 100)
        #expect(Admission.order([long, shortAfter300], priority: nil, now: Self.now, predicted: predicted).map(\.enqueuedAt)
            == [shortAfter300.enqueuedAt, long.enqueuedAt])
        #expect(Admission.order([shortAfter100, long], priority: nil, now: Self.now, predicted: predicted).map(\.seq) == [1, 2])
        #expect(Admission.decide(own: long, live: [long, shortAfter100], budget: 1, priority: nil, now: Self.now, predicted: predicted)
            == .admitted)
    }

    /// A zero-second history (instant no-ops) must not divide by zero: it ranks as a 1 s run.
    @Test func zeroPredictionRanksAsOneSecond() {
        let instant = Self.ticket(1, waited: 10), quick = Self.ticket(2, waited: 10)
        let predicted = Self.prediction([1: 0, 2: 2])
        #expect(Admission.order([quick, instant], priority: nil, now: Self.now, predicted: predicted).map(\.seq) == [1, 2])
    }

    /// Mixed versions (an older PATH `xcslot` orders by `seq`): its tickets (no `ratioOrder`) rank after every ranked one, so
    /// a ranked ticket never waits on an older writer's, which may be waiting on it (no mutual wait, no idle pool).
    @Test func olderWriterTicketsRankAfterRankedOnes() {
        let old = Self.ticket(1, ratioOrder: nil), new = Self.ticket(2)
        let predicted = Self.prediction([1: 10, 2: 600])
        #expect(Admission.order([old, new], priority: nil, now: Self.now, predicted: predicted).map(\.seq) == [2, 1])
        #expect(Admission.decide(own: new, live: [old, new], budget: 1, priority: nil, now: Self.now, predicted: predicted) == .admitted)
        // Among themselves, by seq; a priority worktree still beats everything.
        let older = Self.ticket(0, ratioOrder: nil)
        #expect(Admission.order([old, new, older], priority: nil, now: Self.now, predicted: predicted).map(\.seq) == [2, 0, 1])
        let priority = Priority(worktree: "/r/p", until: Self.now.addingTimeInterval(60))
        let prioritized = Self.ticket(3, worktree: "/r/p", ratioOrder: nil)
        #expect(Admission.order([new, prioritized], priority: priority, now: Self.now, predicted: predicted).map(\.seq) == [3, 2])
    }

    /// The history is read only when the order could depend on it: two or more ranked, unprioritized waiters.
    @Test func predictionNeededOnlyWithTwoRankedWaiters() {
        let priority = Priority(worktree: "/r/p", until: Self.now.addingTimeInterval(60))
        let one = Self.ticket(1), two = Self.ticket(2), prioritized = Self.ticket(3, worktree: "/r/p"), old = Self.ticket(4, ratioOrder: nil)
        #expect(!Admission.needsPrediction([], priority: nil, now: Self.now))
        #expect(!Admission.needsPrediction([one], priority: nil, now: Self.now))
        #expect(!Admission.needsPrediction([one, prioritized, old], priority: priority, now: Self.now))
        #expect(Admission.needsPrediction([one, two], priority: nil, now: Self.now))
        #expect(Admission.needsPrediction([one, prioritized], priority: nil, now: Self.now))
        #expect(Admission.needsPrediction([one, prioritized], priority: Priority(worktree: "/r/p", until: Self.now), now: Self.now))
    }

    @Test func priorityWorktreeStillFirst() {
        let long = Self.ticket(1, worktree: "/r/b"), short = Self.ticket(2, worktree: "/r/a")
        let aged = Self.ticket(3, worktree: "/r/a", waited: Admission.agingThreshold)
        let priority = Priority(worktree: "/r/b", until: Self.now.addingTimeInterval(60))
        let predicted = Self.prediction([1: 900, 2: 10, 3: 10])
        #expect(Admission.order([aged, short, long], priority: priority, now: Self.now, predicted: predicted).map(\.seq) == [1, 3, 2])
    }

    @Test func unknownLabelUsesThePoolMedian() {
        // Pool median of all five runs = 100: the unknown `t4` sorts between `t2` (50) and `t3` (500).
        let predicted = Self.prediction([1: 10, 2: 50, 3: 500, 5: 100, 6: 1000])
        let b = Self.ticket(2), c = Self.ticket(3), unknown = Self.ticket(4)
        #expect(predicted.seconds(for: unknown) == 100)
        #expect(Admission.order([c, unknown, b], priority: nil, now: Self.now, predicted: predicted).map(\.seq) == [2, 4, 3])
    }

    /// Backfill walks the predicted order: a short heavy ticket that fits reserves the capacity a longer, older light one wanted.
    @Test func backfillFollowsPredictedOrder() {
        let running = Self.ticket(1, admitted: -5)
        let lightLong = Self.ticket(2), heavyShort = Self.ticket(3, weight: 2)
        let live = [running, lightLong, heavyShort]
        #expect(Admission.decide(own: lightLong, live: live, budget: 3, priority: nil, now: Self.now) == .admitted)
        let predicted = Self.prediction([2: 600, 3: 30])
        #expect(Admission.decide(own: heavyShort, live: live, budget: 3, priority: nil, now: Self.now, predicted: predicted) == .admitted)
        #expect(Admission.decide(own: lightLong, live: live, budget: 3, priority: nil, now: Self.now, predicted: predicted)
            == .waiting(position: 2, used: 1, budget: 3, holders: [running]))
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

    @Test func pressureHoldsEveryFittingTicketAndLeavesTheRestInLine() {
        let running = Self.ticket(1, admitted: -5), head = Self.ticket(2), behind = Self.ticket(3), last = Self.ticket(4)
        let live = [running, head, behind, last]
        #expect(Self.decide(behind, live, budget: 3, memory: .warn) == .waitingForMemory(level: .warn, used: 1, budget: 3, holders: [running]))
        #expect(Self.decide(last, live, budget: 3, memory: .warn) == .waiting(position: 3, used: 1, budget: 3, holders: [running]))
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
