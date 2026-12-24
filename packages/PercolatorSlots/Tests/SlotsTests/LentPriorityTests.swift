import Darwin
import Foundation
@testable import Slots
import SlotsClient
import Testing

/// `xcslot run --prioritize-worktree` (#1561): a running lock ticket lends its worktree priority in the other pools.
@Suite(.timeLimit(.minutes(1))) struct LentPriorityTests {
    let root = TempRoot()
    var store: SlotStore { SlotStore(root: root.url) }

    func enqueue(_ worktree: String, pool: String = "xcode", lends: Bool = false) throws -> HeldTicket {
        try store.enqueue(
            pool: pool, weight: 1, identity: WorkspaceIdentity(project: "p", worktree: worktree), label: "job", command: ["x"], lendsPriority: lends
        )
    }

    func waitingWorktrees(_ pool: String = "xcode") throws -> [String]? {
        try store.snapshot().pools.first { $0.name == pool }?.waiting.map(\.worktree)
    }

    // MARK: - Order

    @Test func liftedTicketsGoAfterTheManualPriorityAndBeforeTheRankedLine() {
        let ranked = AdmissionTests.ticket(1, worktree: "/r/a"), lifted = AdmissionTests.ticket(2, worktree: "/r/b")
        let liftedLater = AdmissionTests.ticket(3, worktree: "/r/b"), manual = AdmissionTests.ticket(4, worktree: "/r/c")
        let priority = Priority(worktree: "/r/c", until: AdmissionTests.now.addingTimeInterval(60))
        let line = Admission.order([ranked, liftedLater, lifted, manual], priority: priority, now: AdmissionTests.now, lent: ["/r/b"])
        #expect(line.map(\.seq) == [4, 2, 3, 1])
    }

    @Test func aNestedWorktreeIsNotLifted() {
        let nested = AdmissionTests.ticket(2, worktree: "/r/b/.wt/x"), first = AdmissionTests.ticket(1, worktree: "/r/a")
        #expect(Admission.order([nested, first], priority: nil, now: AdmissionTests.now, lent: ["/r/b"]).map(\.seq) == [1, 2])
    }

    /// An older xcslot orders the line without the lift: lifting its ticket could leave both waiting on each other.
    @Test func anOlderWritersTicketIsNotLifted() {
        var old = AdmissionTests.ticket(2, worktree: "/r/b")
        old.lentOrder = nil
        let new = AdmissionTests.ticket(1, worktree: "/r/a")
        #expect(Admission.order([old, new], priority: nil, now: AdmissionTests.now, lent: ["/r/b"]).map(\.seq) == [1, 2])
        #expect(Admission.decide(own: new, live: [old, new], budget: 1, priority: nil, now: AdmissionTests.now, lent: ["/r/b"]) == .admitted)
    }

    @Test func liftedTicketsNeedNoPrediction() {
        let a = AdmissionTests.ticket(1, worktree: "/r/a"), b = AdmissionTests.ticket(2, worktree: "/r/b")
        #expect(Admission.needsPrediction([a, b], priority: nil, now: AdmissionTests.now))
        #expect(!Admission.needsPrediction([a, b], priority: nil, now: AdmissionTests.now, lent: ["/r/b"]))
    }

    // MARK: - Store

    @Test func aHeldLockLiftsItsWorktreeUntilReleased() throws {
        let lock = try enqueue("/r/b", pool: "integrate", lends: true)
        let a = try enqueue("/r/a"), b = try enqueue("/r/b")
        #expect(try waitingWorktrees() == ["/r/a", "/r/b"], "waiting for the lock lends nothing")
        #expect(try lock.tryAdmit(budget: 1, now: Date()) == .admitted)
        #expect(try waitingWorktrees() == ["/r/b", "/r/a"])
        #expect(try store.snapshot().pools.first { $0.name == "xcode" }?.lenders == [PriorityLender(pool: "integrate", worktree: "/r/b")])
        #expect(try a.tryAdmit(budget: 1, now: Date()) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        lock.release()
        #expect(try waitingWorktrees() == ["/r/a", "/r/b"])
        #expect(try store.snapshot().pools.first { $0.name == "xcode" }?.lenders == nil)
        #expect(try b.tryAdmit(budget: 1, now: Date()) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        #expect(try a.tryAdmit(budget: 1, now: Date()) == .admitted)
    }

    @Test func aLiftedTicketIsAdmittedFirstAndKeepsDefaultQoS() throws {
        let lock = try enqueue("/r/b", pool: "integrate", lends: true)
        #expect(try lock.tryAdmit(budget: 1, now: Date()) == .admitted)
        let a = try enqueue("/r/a"), b = try enqueue("/r/b")
        #expect(try b.tryAdmit(budget: 1, now: Date()) == .admitted)
        #expect(b.prioritizedAtAdmission)
        #expect(try a.tryAdmit(budget: 2, now: Date()) == .admitted)
        #expect(!a.prioritizedAtAdmission)
    }

    @Test func aHeldLockWithoutTheOptionLendsNothing() throws {
        let lock = try enqueue("/r/b", pool: "integrate")
        #expect(try lock.tryAdmit(budget: 1, now: Date()) == .admitted)
        let a = try enqueue("/r/a"), b = try enqueue("/r/b")
        #expect(try waitingWorktrees() == ["/r/a", "/r/b"])
        _ = (a, b)
    }

    @Test func theLocksOwnLineKeepsItsOrder() throws {
        let lock = try enqueue("/r/b", pool: "integrate", lends: true)
        #expect(try lock.tryAdmit(budget: 1, now: Date()) == .admitted)
        let next = try enqueue("/r/a", pool: "integrate", lends: true), again = try enqueue("/r/b", pool: "integrate", lends: true)
        #expect(try waitingWorktrees("integrate") == ["/r/a", "/r/b"])
        _ = (next, again)
    }

    /// A crashed holder's file (no lock on it), a hand-written one in a built-in pool, and garbage lend nothing.
    @Test func deadForeignAndUnreadableTicketsLendNothing() throws {
        var ticket = AdmissionTests.ticket(9, worktree: "/r/b", admitted: 0)
        ticket.lendsPriority = true
        let data = try StoreCoding.encoder().encode(ticket)
        let dead = root.writeTicket("9-109.json", data, pool: "integrate")
        #expect(store.lenders().isEmpty)
        let holder = ForeignHolder(dead)
        #expect(store.lenders() == [PriorityLender(pool: "integrate", worktree: "/r/b")])
        holder.crash()
        #expect(store.lenders().isEmpty)
        let builtIn = ForeignHolder(root.writeTicket("9-109.json", data, pool: "tests"))
        let garbage = ForeignHolder(root.writeTicket("10-110.json", Data("{".utf8), pool: "integrate"))
        #expect(store.lenders().isEmpty)
        builtIn.crash()
        garbage.crash()
    }

    @Test func ticketsOfOlderWritersDecodeWithoutTheKeys() throws {
        let old = try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"xcode"}"#.utf8))
        #expect(old.lendsPriority == nil && old.lentOrder == nil)
        let wrong = try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"x","lendsPriority":"y","lentOrder":3}"#.utf8))
        #expect(wrong.lendsPriority == nil && wrong.lentOrder == nil)
        let held = try enqueue("/r/a")
        #expect(held.ticket.lentOrder == true && held.ticket.lendsPriority == nil)
    }
}
