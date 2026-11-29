import Darwin
import Foundation
@testable import Slots
import SlotsClient
import Testing

/// A waiter killed while queued leaves its place for a retry of the same command (#1008).
@Suite(.timeLimit(.minutes(1))) struct AbandonedWaitTests {
    let root = TempRoot()
    var store: SlotStore { SlotStore(root: root.url) }
    let start = Date(timeIntervalSince1970: 2_000_000_000)

    func enqueue(
        worktree: String = "/r/main", command: [String] = ["xcodebuild", "build"], now: Date? = nil
    ) throws -> HeldTicket {
        try store.enqueue(
            pool: "xcode", weight: 1, identity: WorkspaceIdentity(project: "proj", worktree: worktree), label: "job",
            command: command, now: now ?? start
        )
    }

    var abandonedFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.abandonedDir("xcode").path)) ?? []).sorted()
    }

    /// A first attempt, then another waiter (arrived after it), then the first is killed (fd dropped, file left as a
    /// crash leaves it).
    func killedFirstAttempt() throws -> (first: Ticket, later: HeldTicket) {
        let first = try enqueue()
        let later = try enqueue(command: ["swift", "test"], now: start.addingTimeInterval(30))
        let ticket = first.ticket
        first.abandonForTesting()
        return (ticket, later)
    }

    @Test func aRetryOfAKilledWaiterKeepsItsAgeAndPlace() throws {
        let (first, later) = try killedFirstAttempt()
        let retry = try enqueue(now: start.addingTimeInterval(60))
        #expect(retry.ticket.seq > later.ticket.seq)
        #expect(retry.ticket.enqueuedAt == first.enqueuedAt)
        #expect(retry.ticket.orderSeq == first.seq)
        #expect(retry.ticket.lineSeq == first.seq)
        #expect(abandonedFiles.isEmpty, "consumed by the retry")
        // FIFO (no history): the retry is ahead of the waiter that arrived after its first attempt.
        let line = Admission.order([later.ticket, retry.ticket], priority: nil, now: start.addingTimeInterval(61))
        #expect(line.map(\.seq) == [retry.ticket.seq, later.ticket.seq])
        #expect(Admission.decide(own: later.ticket, live: [later.ticket, retry.ticket], budget: 1, priority: nil, now: start) != .admitted)
    }

    @Test func theTombstoneIsUsedOnce() throws {
        _ = try killedFirstAttempt()
        let retry = try enqueue(now: start.addingTimeInterval(60))
        let again = try enqueue(now: start.addingTimeInterval(61))
        #expect(retry.ticket.orderSeq != nil)
        #expect(again.ticket.orderSeq == nil)
        #expect(again.ticket.enqueuedAt != retry.ticket.enqueuedAt)
    }

    @Test(arguments: [
        (["xcodebuild", "build", "-scheme", "Other"], "/r/main"),
        (["xcodebuild", "build"], "/r/other"),
    ])
    func anotherCommandOrWorktreeStartsOver(_ command: [String], _ worktree: String) throws {
        _ = try killedFirstAttempt()
        let other = try enqueue(worktree: worktree, command: command, now: start.addingTimeInterval(60))
        #expect(other.ticket.orderSeq == nil)
        #expect(abandonedFiles.count == 1, "still there for the real retry")
    }

    @Test func expiresAfterTheWindow() throws {
        _ = try killedFirstAttempt()
        // The kill is noticed by the next sweep (the killed waiter itself writes nothing).
        _ = try enqueue(command: ["make"], now: start.addingTimeInterval(40))
        let retry = try enqueue(now: start.addingTimeInterval(40 + AbandonedWait.window + 1))
        #expect(retry.ticket.orderSeq == nil)
        #expect(abandonedFiles.isEmpty, "expired tombstones are deleted")
    }

    @Test func aRetryChainKeepsTheOriginalAge() throws {
        let (first, _) = try killedFirstAttempt()
        let retry = try enqueue(now: start.addingTimeInterval(60))
        retry.abandonForTesting()
        let third = try enqueue(now: start.addingTimeInterval(120))
        #expect(third.ticket.enqueuedAt == first.enqueuedAt)
        #expect(third.ticket.orderSeq == first.seq)
    }

    @Test func aSignalledWaiterLeavesItsPlaceAndGoesAtOnce() throws {
        let first = try enqueue()
        let ticket = first.ticket
        first.abandon(now: start.addingTimeInterval(5))
        #expect(root.ticketFiles().isEmpty, "the line sees the waiter gone at once")
        #expect(abandonedFiles.count == 1)
        #expect(throws: SlotError.released) { try first.tryAdmit(budget: 1, now: start) }
        first.abandon()
        let retry = try enqueue(now: start.addingTimeInterval(10))
        #expect(retry.ticket.enqueuedAt == ticket.enqueuedAt)
        #expect(retry.ticket.orderSeq == ticket.seq)
    }

    @Test func aBusyPoolLockLeavesTheWaiterToTheNextSweep() async throws {
        let first = try enqueue()
        let ticket = first.ticket
        // Another open file description holding the pool lock (as another process would).
        let fd = try FileLock.open(store.lockPath("xcode"), flags: O_RDWR | O_CREAT)
        try FileLock.lock(fd)
        first.abandon(now: start)
        FileLock.close(fd)
        #expect(root.ticketFiles() == ["\(ticket.seq)-\(getpid()).json"], "left in place, its lock dropped")
        let file = root.ticketsDir().appending(path: "\(ticket.seq)-\(getpid()).json")
        #expect(await eventually { !isLockedElsewhere(file) }, "a forked child may hold it until its exec")
        let retry = try enqueue(now: start.addingTimeInterval(10))
        #expect(retry.ticket.orderSeq == ticket.seq)
    }

    @Test func abandoningAnAdmittedTicketIsARelease() throws {
        let holder = try enqueue()
        #expect(try holder.tryAdmit(budget: 1, now: start) == .admitted)
        holder.abandon(now: start)
        #expect(root.ticketFiles().isEmpty)
        #expect(abandonedFiles.isEmpty)
        let busy = try enqueue(command: ["make"])
        #expect(try busy.tryAdmit(budget: 1, now: start) == .admitted)
        let fd = try FileLock.open(store.lockPath("xcode"), flags: O_RDWR | O_CREAT)
        try FileLock.lock(fd)
        busy.abandon(now: start)
        FileLock.close(fd)
        #expect(root.ticketFiles().isEmpty, "a holder is deleted even without the lock")
        #expect(abandonedFiles.isEmpty)
    }

    @Test func twoKilledAttemptsOfOneCommandKeepTheOlderPlace() throws {
        let older = try enqueue(), newer = try enqueue()
        let olderTicket = older.ticket
        newer.abandonForTesting()
        older.abandonForTesting()
        _ = try enqueue(command: ["make"], now: start.addingTimeInterval(5))  // sweeps both, in any order
        #expect(abandonedFiles.count == 1)
        let retry = try enqueue(now: start.addingTimeInterval(10))
        #expect(retry.ticket.orderSeq == olderTicket.seq)
        #expect(retry.ticket.enqueuedAt == olderTicket.enqueuedAt)
    }

    @Test func aReleaseRacingASweepLeavesNothing() throws {
        let first = try enqueue()
        let path = root.ticketsDir().appending(path: "\(first.ticket.seq)-\(getpid()).json").path
        // `release` unlinks without the pool lock: the sweep decoded the waiter, then finds it gone (the probe's ENOENT).
        let swept = try FileLock.withLock(at: store.lockPath("xcode")) {
            try store.scan("xcode", reaping: Reaping(now: start, grace: 120) { _ in }, isLive: { _, _ in
                first.release()
                return false
            })
        }
        #expect(swept.live.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(abandonedFiles.isEmpty, "a released ticket keeps no place")
    }

    @Test func aCommandDifferingPastTheStoredTextStartsOver() throws {
        let long = String(repeating: "x", count: Ticket.maxCommandLength)
        let first = try enqueue(command: ["xcodebuild", long, "-only-testing:A"])
        first.abandonForTesting()
        let other = try enqueue(command: ["xcodebuild", long, "-only-testing:B"], now: start.addingTimeInterval(10))
        #expect(other.ticket.command == first.ticket.command, "same stored text")
        #expect(other.ticket.orderSeq == nil)
        let retry = try enqueue(command: ["xcodebuild", long, "-only-testing:A"], now: start.addingTimeInterval(20))
        #expect(retry.ticket.orderSeq == first.ticket.seq)
    }

    @Test func argvIsHashedWhole() {
        #expect(Ticket.commandHash(["a b"]) != Ticket.commandHash(["a", "b"]))
        #expect(Ticket.commandHash(["a", "b"]) == Ticket.commandHash(["a", "b"]))
    }

    @Test func aGiveUpOrNormalReleaseLeavesNothing() throws {
        let first = try enqueue()
        first.release()
        let retry = try enqueue(now: start.addingTimeInterval(10))
        #expect(retry.ticket.orderSeq == nil)
        #expect(abandonedFiles.isEmpty)
    }

    @Test func aCrashedHolderLeavesNothing() throws {
        let holder = try enqueue()
        #expect(try holder.tryAdmit(budget: 1, now: start) == .admitted)
        holder.abandonForTesting()
        let retry = try enqueue(now: start.addingTimeInterval(10))
        #expect(retry.ticket.orderSeq == nil)
        #expect(abandonedFiles.isEmpty)
    }

    @Test func aWaiterSweptByAnotherWaitersWakeLeavesItsPlace() throws {
        let (first, later) = try killedFirstAttempt()
        _ = try later.tryAdmit(budget: 1, now: start.addingTimeInterval(45))
        #expect(root.ticketFiles() == ["\(later.ticket.seq)-\(getpid()).json"])
        #expect(abandonedFiles.count == 1)
        let retry = try enqueue(now: start.addingTimeInterval(60))
        #expect(retry.ticket.orderSeq == first.seq)
    }

    @Test func snapshotLeavesAKilledWaiterForTheNextSweep() throws {
        let (first, _) = try killedFirstAttempt()
        let pool = try #require(try store.snapshot().pools.first)
        #expect(!pool.waiting.contains { $0.seq == first.seq }, "dead: not in the line")
        #expect(root.ticketFiles().contains("\(first.seq)-\(getpid()).json"), "read-only: left for a sweep")
        #expect(abandonedFiles.isEmpty, "snapshot creates nothing")
        let retry = try enqueue(now: start.addingTimeInterval(60))
        #expect(retry.ticket.orderSeq == first.seq)
    }

    @Test func hostileTombstonesNeverWinAPlace() throws {
        try StoreFiles.createDirectory(store.abandonedDir("xcode"))
        let hash = Ticket.commandHash(["xcodebuild", "build"])
        let name = AbandonedWait.fileName(worktree: "/r/main", commandHash: hash)
        let url = store.abandonedDir("xcode").appending(path: name)
        // Garbage → ignored and deleted.
        try Data("{nope".utf8).write(to: url)
        #expect(try enqueue().ticket.orderSeq == nil)
        #expect(abandonedFiles.isEmpty)
        // Abandoned "in the future" (clock change, forged) → expired.
        let future = AbandonedWait(
            worktree: "/r/main", commandHash: hash, enqueuedAt: start, lineSeq: 1,
            abandonedAt: start.addingTimeInterval(AbandonedWait.window * 2)
        )
        try StoreCoding.encoder().encode(future).write(to: url)
        #expect(try enqueue(now: start.addingTimeInterval(1)).ticket.orderSeq == nil)
        // A colliding name with another command → not inherited.
        let other = AbandonedWait(worktree: "/r/main", commandHash: "0", enqueuedAt: start, lineSeq: 1, abandonedAt: start)
        try StoreCoding.encoder().encode(other).write(to: url)
        #expect(try enqueue(now: start.addingTimeInterval(2)).ticket.orderSeq == nil)
    }

    @Test func orderSeqNeverMovesATicketBehindItsSeq() throws {
        let ticket = Ticket(
            seq: 5, pid: 1, pool: "xcode", weight: 1, project: "", worktree: "", label: "", command: "", enqueuedAt: start,
            orderSeq: 9
        )
        #expect(ticket.lineSeq == 5)
        let data = try StoreCoding.encoder().encode(ticket)
        #expect(try StoreCoding.decoder().decode(Ticket.self, from: data).orderSeq == 9)
        let old = try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":3,"pid":1,"pool":"xcode"}"#.utf8))
        #expect(old.orderSeq == nil && old.lineSeq == 3)
    }

    @Test func priorityAndRatioTiesOrderByLineSeq() {
        func ticket(_ seq: UInt64, orderSeq: UInt64? = nil, worktree: String = "/r/p") -> Ticket {
            Ticket(
                seq: seq, pid: 1, pool: "xcode", weight: 1, project: "", worktree: worktree, label: "", command: "",
                enqueuedAt: start, orderSeq: orderSeq
            )
        }
        let priority = Priority(worktree: "/r/p", until: start.addingTimeInterval(600))
        let line = Admission.order([ticket(2), ticket(7, orderSeq: 1)], priority: priority, now: start)
        #expect(line.map(\.seq) == [7, 2])
    }
}
