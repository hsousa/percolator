import Darwin
import Foundation
@testable import Slots
import SlotsClient
import Testing

/// `QueueAPI` (#1058): the cancel safety rules, and the documents `prioritize`/`cancel` answer with.
@Suite(.timeLimit(.minutes(1))) struct QueueAPITests {
    let root = TempRoot()
    var store: SlotStore { SlotStore(root: root.url) }

    private final class Signals {
        var calls: [(pid: Int32, signal: Int32)] = []
        var result: Int32 = 0
    }

    private func enqueue() throws -> HeldTicket {
        try store.enqueue(pool: "xcode", weight: 1, identity: WorkspaceIdentity(project: "p", worktree: "/w"), label: "l", command: ["make"])
    }

    private func cancel(
        _ seq: UInt64, pool: String = "xcode", in store: SlotStore? = nil, signals: Signals,
        start: (Int32) -> Date? = QueueAPI.processStart
    ) -> Result<SlotsCancelled, SlotsQueueError> {
        QueueAPI.cancel(pool: pool, seq: seq, store: store ?? self.store, processStart: start) { pid, signal in
            signals.calls.append((pid, signal))
            return signals.result
        }
    }

    private func code(_ result: Result<SlotsCancelled, SlotsQueueError>) -> SlotsQueueError.Code? {
        if case .failure(let error) = result { error.code } else { nil }
    }

    @Test func cancelSendsSIGTERMToTheLiveTicketsProcess() throws {
        let held = try enqueue()
        defer { held.release() }
        let signals = Signals()
        let id = "xcode:\(held.ticket.seq)"
        #expect(cancel(held.ticket.seq, signals: signals) == .success(SlotsCancelled(id: id)))
        #expect(signals.calls.map(\.pid) == [getpid()])
        #expect(signals.calls.map(\.signal) == [SIGTERM])
    }

    @Test func aReleasedOrUnknownTicketIsNeverSignalled() throws {
        let held = try enqueue()
        let seq = held.ticket.seq
        let signals = Signals()
        #expect(code(cancel(seq + 1, signals: signals)) == .notFound)
        #expect(code(cancel(seq, pool: "vm", signals: signals)) == .notFound)
        held.release()
        #expect(code(cancel(seq, signals: signals)) == .notFound)
        #expect(signals.calls.isEmpty)
    }

    @Test func aTicketReleasedWhileItsProcessIsBeingCheckedIsNeverSignalled() throws {
        let held = try enqueue()
        defer { held.release() }
        let signals = Signals()
        let result = cancel(held.ticket.seq, signals: signals) { pid in
            held.release()
            return QueueAPI.processStart(pid)
        }
        #expect(code(result) == .notFound)
        #expect(signals.calls.isEmpty)
    }

    @Test func aProcessThatStartedAfterTheTicketWasQueuedIsARecycledPid() throws {
        let held = try enqueue()
        defer { held.release() }
        let signals = Signals()
        let later = try #require(held.ticket.writerStartedAt).addingTimeInterval(60)
        #expect(code(cancel(held.ticket.seq, signals: signals) { _ in later }) == .notFound)
        #expect(signals.calls.isEmpty)
    }

    @Test func aProcessReplacedBetweenTheTwoReadsIsNeverSignalled() throws {
        let held = try enqueue()
        defer { held.release() }
        let signals = Signals()
        var reads = 0
        let writer = try #require(held.ticket.writerStartedAt)
        let result = cancel(held.ticket.seq, signals: signals) { _ in
            reads += 1
            return writer.addingTimeInterval(TimeInterval(reads - 1))
        }
        #expect(code(result) == .notFound)
        #expect(signals.calls.isEmpty)
    }

    @Test func anUnreadableStartTimeLeavesTheHeldLockAsProof() throws {
        let held = try enqueue()
        defer { held.release() }
        let signals = Signals()
        #expect(code(cancel(held.ticket.seq, signals: signals) { _ in nil }) == nil)
        #expect(signals.calls.count == 1)
    }

    @Test func enqueueRecordsItsProcesssStart() throws {
        let held = try enqueue()
        defer { held.release() }
        let start = try #require(QueueAPI.processStart(getpid()))
        #expect(abs(try #require(held.ticket.writerStartedAt).timeIntervalSince(start)) < 0.01)
    }

    /// A retry inherits its abandoned wait's old `enqueuedAt` (#1008), long before its own process started.
    @Test func aRetryThatInheritedAnOlderPlaceIsStillCancellable() throws {
        var abandoned = try enqueue().ticket
        abandoned.enqueuedAt = Date().addingTimeInterval(-300)
        store.recordAbandoned(abandoned, pool: "xcode", now: Date())
        let retry = try enqueue()
        defer { retry.release() }
        #expect(retry.ticket.enqueuedAt.timeIntervalSinceNow < -200)
        let signals = Signals()
        #expect(code(cancel(retry.ticket.seq, signals: signals)) == nil)
        #expect(signals.calls.count == 1)
    }

    @Test func aPidLivenessStoreStillRefusesARecycledPid() throws {
        root.writeTicket("5-\(getpid()).json", Data(#"{"seq":5,"pid":\#(getpid()),"pool":"xcode","writerStartedAt":"2001-01-01T00:00:00Z"}"#.utf8))
        let signals = Signals()
        #expect(code(cancel(5, in: SlotStore(root: root.url, liveness: .pidAlive), signals: signals)) == .notFound)
        #expect(signals.calls.isEmpty)
    }

    /// An older writer's ticket has no `writerStartedAt`: the held lock is the proof.
    @Test func aTicketWithoutAWriterStartSkipsTheStartComparison() throws {
        let file = root.writeTicket("5-\(getpid()).json", Data(#"{"seq":5,"pid":\#(getpid()),"pool":"xcode"}"#.utf8))
        let holder = ForeignHolder(file)
        defer { holder.crash() }
        let signals = Signals()
        #expect(code(cancel(5, signals: signals)) == nil)
        #expect(signals.calls.map(\.pid) == [getpid()])
    }

    @Test func pidOneIsNeverSignalled() throws {
        root.writeTicket("5-1.json", Data(#"{"seq":5,"pid":1,"pool":"xcode"}"#.utf8))
        let store = SlotStore(root: root.url, liveness: .pidAlive)
        let signals = Signals()
        #expect(code(cancel(5, in: store, signals: signals)) == .notFound)
        #expect(signals.calls.isEmpty)
    }

    @Test(arguments: [(ESRCH, SlotsQueueError.Code.notFound), (EPERM, SlotsQueueError.Code.failed)])
    func aRefusedSignalMapsToItsCode(_ errno: Int32, _ expected: SlotsQueueError.Code) throws {
        let held = try enqueue()
        defer { held.release() }
        let signals = Signals()
        signals.result = errno
        #expect(code(cancel(held.ticket.seq, signals: signals)) == expected)
        #expect(signals.calls.count == 1)
    }

    @Test func anUnreadableStoreIsFailedForBoth() throws {
        let file = root.url.appending(path: "file")
        try Data().write(to: file)
        let broken = SlotStore(root: file)
        let signals = Signals()
        #expect(code(cancel(1, in: broken, signals: signals)) == .failed)
        let prioritized = QueueAPI.prioritize(worktree: "/w", duration: .seconds(60), exclude: [], store: broken)
        guard case .failure(let error) = prioritized else { Issue.record("expected failure"); return }
        #expect(error.code == .failed)
        #expect(throws: (any Error).self) { try QueueAPI.status(store: broken, environment: [:]) }
    }

    @Test func prioritizeWritesUntilNowPlusTheDuration() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let result = QueueAPI.prioritize(worktree: "/w", duration: .seconds(60), exclude: [], store: store, now: now)
        #expect(result == .success(SlotsPrioritized(worktree: "/w", until: now.addingTimeInterval(60))))
    }

    @Test func statusListsXcodeAndEveryTicket() throws {
        #expect(try QueueAPI.status(store: store, environment: [:]).pools.map(\.name) == ["xcode"])
        let held = try enqueue()
        defer { held.release() }
        #expect(try QueueAPI.status(store: store, environment: [:]).pools.first?.waiting.map(\.worktree) == ["/w"])
    }

    @Test func processStartIsOursAndNilForAGonePid() throws {
        let start = try #require(QueueAPI.processStart(getpid()))
        #expect(start <= Date() && start > Date().addingTimeInterval(-86_400))
        #expect(QueueAPI.processStart(Int32.max) == nil)
    }
}
