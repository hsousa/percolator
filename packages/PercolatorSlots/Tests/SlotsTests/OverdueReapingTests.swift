import Darwin
import Foundation
@testable import Slots
import Synchronization
import Testing

final class PidRecorder: Sendable {
    private let pids = Mutex<[pid_t]>([])
    func record(_ pid: pid_t) { pids.withLock { $0.append(pid) } }
    var value: [pid_t] { pids.withLock { $0 } }
    var terminate: Terminate { { [self] pid in record(pid) } }
}

/// Ticket `maxRun`/`lastActivityAt`, overdue reaping in the enqueue/tryAdmit sweep, `touchActivity`.
@Suite(.timeLimit(.minutes(1))) struct OverdueReapingTests {
    let root = TempRoot()
    var store: SlotStore { SlotStore(root: root.url) }
    let admittedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let grace = SlotStore.overdueGrace
    static let foreignPid: Int32 = 4242

    /// An admitted ticket of another (live: flock-held) process.
    func foreign(seq: UInt64 = 1, pid: Int32 = foreignPid, maxRun: Int?, extra: String = "") -> ForeignHolder {
        let at = admittedAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let cap = maxRun.map { #","maxRun":\#($0)"# } ?? ""
        let json = #"{"seq":\#(seq),"pid":\#(pid),"pool":"xcode","weight":1,"label":"x","enqueuedAt":"\#(at)","admittedAt":"\#(at)"\#(cap)\#(extra)}"#
        return ForeignHolder(root.writeTicket("\(seq)-\(pid).json", Data(json.utf8)))
    }

    func waiter() throws -> HeldTicket {
        try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "w", command: ["w"])
    }

    // MARK: - Ticket fields

    @Test func maxRunDecodesTolerantly() throws {
        func decode(_ extra: String) throws -> Ticket {
            try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"xcode"\#(extra)}"#.utf8))
        }
        #expect(try decode("").maxRun == nil)
        #expect(try decode(#","maxRun":600"#).maxRun == 600)
        #expect(try decode(#","maxRun":"600""#).maxRun == nil)
        #expect(try decode(#","maxRun":3.5"#).maxRun == nil)
        #expect(try decode(#","maxRun":null"#).maxRun == nil)
        #expect(try decode(#","maxRun":[1]"#).maxRun == nil)
        #expect(try decode(#","maxRun":0"#).maxRun == nil)
        #expect(try decode(#","maxRun":-5"#).maxRun == nil)
        // A wrong-typed maxRun leaves the rest of the ticket intact.
        let ticket = try decode(#","maxRun":"x","label":"keep""#)
        #expect(ticket.label == "keep" && ticket.maxRun == nil)
    }

    @Test func ticketMaxIdleDecodesTolerantly() throws {
        func decode(_ json: String) throws -> Ticket { try StoreCoding.decoder().decode(Ticket.self, from: Data(json.utf8)) }
        #expect(try decode(#"{"seq":1,"pid":2,"pool":"xcode","maxIdle":600}"#).maxIdle == 600)
        #expect(try decode(#"{"seq":1,"pid":2,"pool":"xcode","maxIdle":0}"#).maxIdle == nil)
        #expect(try decode(#"{"seq":1,"pid":2,"pool":"xcode","maxIdle":"x"}"#).maxIdle == nil)
        #expect(try decode(#"{"seq":1,"pid":2,"pool":"xcode"}"#).maxIdle == nil)
    }

    @Test func lastActivityAtDecodesTolerantlyAndEncodesOnlyWhenSet() throws {
        let plain = try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"xcode"}"#.utf8))
        #expect(plain.lastActivityAt == nil)
        let bad = try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"xcode","lastActivityAt":7}"#.utf8))
        #expect(bad.lastActivityAt == nil)
        let text = String(decoding: try StoreCoding.encoder().encode(plain), as: UTF8.self)
        #expect(!text.contains("lastActivityAt") && !text.contains("maxRun"))
    }

    @Test func enqueueWritesMaxRunButNotLastActivity() throws {
        let held = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "j", command: ["c"], maxRun: 90)
        #expect(held.ticket.maxRun == 90 && held.ticket.lastActivityAt == nil)
        let file = try #require(root.ticketFiles().first)
        let text = try String(contentsOf: root.ticketsDir().appending(path: file), encoding: .utf8)
        #expect(text.contains("\"maxRun\":90"))
        #expect(!text.contains("lastActivityAt"))
        let uncapped = try waiter()
        #expect(uncapped.ticket.maxRun == nil)
    }

    @Test func runningTicketsReportFileMtimeAsLastActivity() throws {
        let running = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "r", command: ["r"], maxRun: 600)
        let queued = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "q", command: ["q"])
        #expect(try running.tryAdmit(budget: 1, now: Date()) == .admitted)
        let stamp = Date(timeIntervalSinceNow: -100).rounded()
        try running.touchActivity(at: stamp)
        let pool = try #require(try store.snapshot().pools.first)
        let activity = try #require(pool.running.first?.lastActivityAt)
        #expect(abs(activity.timeIntervalSince(stamp)) < 0.01)
        #expect(pool.waiting.first?.label == "q" && pool.waiting.first?.lastActivityAt == nil)
        _ = queued
    }

    @Test func failedMtimeStatLeavesLastActivityNilAndKeepsTicket() throws {
        let running = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "r", command: ["r"], maxRun: 600)
        #expect(try running.tryAdmit(budget: 1, now: Date()) == .admitted)
        let scanned = try store.scan("xcode", reaping: nil) { _ in nil }
        #expect(scanned.live.map(\.label) == ["r"])
        #expect(scanned.live.first?.lastActivityAt == nil)
        #expect(root.ticketFiles().count == 1)
    }

    @Test func enqueueThrowsWhenItsSweepCannotListTickets() throws {
        let tickets = root.ticketsDir()
        try FileManager.default.createDirectory(at: tickets, withIntermediateDirectories: true)
        #expect(chmod(tickets.path, 0o300) == 0)  // writable but not listable: only the sweep fails
        defer { chmod(tickets.path, 0o755) }
        #expect(throws: SlotError.self) { try waiter() }
        #expect(chmod(tickets.path, 0o755) == 0)
        #expect(root.ticketFiles().isEmpty, "nothing written when the sweep failed")
    }

    @Test func touchActivityDoesNotWakeChanges() async throws {
        let held = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "j", command: ["c"], maxRun: 60)
        #expect(try held.tryAdmit(budget: 1, now: Date()) == .admitted)
        let wakes = Counter()
        let stream = held.changes(tick: .seconds(600))
        let listener = Task {
            for await _ in stream { wakes.increment() }
        }
        defer { listener.cancel() }
        try await Task.sleep(for: .milliseconds(200))
        for offset in 1...5 { try held.touchActivity(at: Date(timeIntervalSinceNow: Double(-offset))) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(wakes.value == 0)
        // Sanity: a real directory change does wake it.
        _ = try waiter()
        #expect(await eventually { wakes.value > 0 })
    }

    @Test func touchActivityAfterReleaseIsHarmless() throws {
        let held = try waiter()
        held.release()
        try held.touchActivity(at: Date())
        #expect(root.ticketFiles().isEmpty)
    }

    // MARK: - Heartbeat

    @Test func heartbeatBumpsCtimeNotMtime() throws {
        let held = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "j", command: ["c"], maxRun: 60)
        #expect(try held.tryAdmit(budget: 1, now: Date()) == .admitted)
        let file = root.ticketsDir().appending(path: "\(held.ticket.seq)-\(getpid()).json").path
        let stamp = Date(timeIntervalSinceNow: -500).rounded()
        try held.touchActivity(at: stamp)
        let before = try #require(SlotStore.changeDate(file))
        usleep(1_100_000)
        try held.heartbeat()
        let after = try #require(SlotStore.changeDate(file))
        #expect(after.timeIntervalSince(before) > 0.9)
        #expect(abs(try #require(SlotStore.modificationDate(file)).timeIntervalSince(stamp)) < 0.01, "activity untouched")
        held.release()
        try held.heartbeat()  // harmless after release
    }

    @Test func overdueButHeartbeatingHolderIsSparedAndSilentOneReaped() throws {
        // Wall-clock overdue (admitted an hour ago by this clock, as after system sleep) yet alive and beating.
        let holder = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "h", command: ["h"], maxRun: 10)
        #expect(try holder.tryAdmit(budget: 1, now: Date(timeIntervalSinceNow: -3600)) == .admitted)
        try holder.heartbeat()
        let recorder = PidRecorder()
        #expect(try store.reapOverdue(pool: "xcode", now: Date(), terminate: recorder.terminate).isEmpty)
        #expect(recorder.value.isEmpty && root.ticketFiles().count == 1)
        // Silent for longer than the grace (stuck / SIGSTOPped xcslot): reaped.
        let reaped = try store.reapOverdue(pool: "xcode", now: Date(timeIntervalSinceNow: grace + 5), terminate: recorder.terminate)
        #expect(reaped.count == 1 && recorder.value == [getpid()])
        #expect(root.ticketFiles().isEmpty)
    }

    // MARK: - Reaping

    @Test func overdueIsReapedOnlyStrictlyPastGrace() throws {
        let holder = foreign(maxRun: 10)
        defer { holder.crash() }
        let recorder = PidRecorder()
        let w = try waiter()
        let edge = admittedAt.addingTimeInterval(10 + grace)
        // Exactly at the limit: not overdue yet.
        #expect(try w.tryAdmit(budget: 1, now: edge, terminate: recorder.terminate) != .admitted)
        #expect(recorder.value.isEmpty)
        #expect(root.ticketFiles().contains("1-\(Self.foreignPid).json"))
        // A second past: reaped, and the slot is free for the waiter in the same pass.
        #expect(try w.tryAdmit(budget: 1, now: edge.addingTimeInterval(1), terminate: recorder.terminate) == .admitted)
        #expect(recorder.value == [Self.foreignPid])
        #expect(!root.ticketFiles().contains("1-\(Self.foreignPid).json"))
    }

    @Test func ticketWithoutMaxRunIsNeverReaped() throws {
        let holder = foreign(maxRun: nil)
        defer { holder.crash() }
        let recorder = PidRecorder()
        let w = try waiter()
        let far = admittedAt.addingTimeInterval(10_000_000)
        #expect(try w.tryAdmit(budget: 1, now: far, terminate: recorder.terminate) != .admitted)
        #expect(recorder.value.isEmpty)
        #expect(root.ticketFiles().contains("1-\(Self.foreignPid).json"))
    }

    @Test func waitingTicketWithMaxRunIsNeverReaped() throws {
        // `admittedAt` absent: a long-queued job is not "overdue".
        let json = #"{"seq":1,"pid":\#(Self.foreignPid),"pool":"xcode","maxRun":1,"enqueuedAt":"2020-01-01T00:00:00.000Z"}"#
        let holder = ForeignHolder(root.writeTicket("1-\(Self.foreignPid).json", Data(json.utf8)))
        defer { holder.crash() }
        let recorder = PidRecorder()
        let reaped = try store.reapOverdue(pool: "xcode", now: Date(), terminate: recorder.terminate)
        #expect(reaped.isEmpty && recorder.value.isEmpty)
        #expect(root.ticketFiles() == ["1-\(Self.foreignPid).json"])
    }

    @Test func snapshotNeverReaps() throws {
        let holder = foreign(maxRun: 1)
        defer { holder.crash() }
        let old = #"{"seq":2,"pid":4343,"pool":"xcode","maxRun":1,"admittedAt":"2020-01-01T00:00:00.000Z","enqueuedAt":"2020-01-01T00:00:00.000Z"}"#
        let oldHolder = ForeignHolder(root.writeTicket("2-4343.json", Data(old.utf8)))
        defer { oldHolder.crash() }
        let pool = try #require(try store.snapshot().pools.first)
        #expect(Set(pool.running.map(\.pid)) == [Self.foreignPid, 4343])
        #expect(root.ticketFiles().sorted() == ["1-\(Self.foreignPid).json", "2-4343.json"])
    }

    @Test func enqueueReapsOverdue() throws {
        let holder = foreign(maxRun: 10)
        defer { holder.crash() }
        let recorder = PidRecorder()
        let held = try store.enqueue(
            pool: "xcode", weight: 1, identity: testIdentity, label: "j", command: ["c"],
            now: admittedAt.addingTimeInterval(10 + grace + 1), terminate: recorder.terminate
        )
        #expect(recorder.value == [Self.foreignPid])
        // Only the new ticket is left (the test's hand-written holder never wrote a `seq` file, so its seq is reused).
        #expect(root.ticketFiles() == ["1-\(getpid()).json"])
        #expect(held.ticket.seq == 1)
    }

    @Test func enqueueBeforeGraceKeepsHolder() throws {
        let holder = foreign(maxRun: 10)
        defer { holder.crash() }
        let recorder = PidRecorder()
        let held = try store.enqueue(
            pool: "xcode", weight: 1, identity: testIdentity, label: "j", command: ["c"],
            now: admittedAt.addingTimeInterval(10 + grace), terminate: recorder.terminate
        )
        #expect(recorder.value.isEmpty)
        #expect(root.ticketFiles().count == 2 && held.ticket.seq == 2)
    }

    @Test func reapOverdueReturnsReapedTickets() throws {
        let holder = foreign(maxRun: 10)
        defer { holder.crash() }
        let recorder = PidRecorder()
        let reaped = try store.reapOverdue(pool: "xcode", now: admittedAt.addingTimeInterval(10 + grace + 1), terminate: recorder.terminate)
        #expect(reaped.map(\.pid) == [Self.foreignPid] && reaped.first?.maxRun == 10)
        #expect(recorder.value == [Self.foreignPid])
        // Second pass finds nothing.
        #expect(try store.reapOverdue(pool: "xcode", now: admittedAt.addingTimeInterval(1000), terminate: recorder.terminate).isEmpty)
        #expect(recorder.value.count == 1)
    }

    @Test func customGraceIsHonored() throws {
        let holder = foreign(maxRun: 10)
        defer { holder.crash() }
        let recorder = PidRecorder()
        let now = admittedAt.addingTimeInterval(10 + 3 + 1)
        #expect(try store.reapOverdue(pool: "xcode", now: now, terminate: recorder.terminate).isEmpty)
        #expect(try store.reapOverdue(pool: "xcode", now: now, terminate: recorder.terminate, grace: 3).count == 1)
    }

    @Test func deadOwnerTicketIsSweptWithoutSignalling() throws {
        // Unlocked file = crashed owner: deleted by liveness, never SIGTERMed (its pid may be reused).
        root.writeTicket(
            "1-99999.json",
            Data(#"{"seq":1,"pid":99999,"pool":"xcode","maxRun":10,"admittedAt":"2020-01-01T00:00:00.000Z"}"#.utf8)
        )
        let recorder = PidRecorder()
        let w = try waiter()
        #expect(try w.tryAdmit(budget: 1, now: Date(), terminate: recorder.terminate) == .admitted)
        #expect(recorder.value.isEmpty)
        #expect(!root.ticketFiles().contains("1-99999.json"))
    }

    @Test func reapedHolderReleaseIsHarmless() throws {
        let holder = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "h", command: ["h"], maxRun: 5)
        let admitted = Date()
        #expect(try holder.tryAdmit(budget: 1, now: admitted) == .admitted)
        let recorder = PidRecorder()
        let other = try waiter()
        let late = admitted.addingTimeInterval(5 + grace + 1)
        #expect(try other.tryAdmit(budget: 1, now: late, terminate: recorder.terminate) == .admitted)
        #expect(recorder.value == [getpid()])
        // The reaped holder's file is gone; its release must not touch the successor's ticket.
        let files = root.ticketFiles()
        #expect(files.count == 1)
        holder.release()
        holder.release()
        #expect(root.ticketFiles() == files)
        try holder.touchActivity(at: Date())
        #expect(root.ticketFiles() == files)
        other.release()
        #expect(root.ticketFiles().isEmpty)
    }
}

private extension Date {
    /// Whole milliseconds, as stored.
    func rounded() -> Date { Date(timeIntervalSince1970: (timeIntervalSince1970 * 1000).rounded() / 1000) }
}
