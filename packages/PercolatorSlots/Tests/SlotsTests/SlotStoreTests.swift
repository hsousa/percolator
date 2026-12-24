import Darwin
import Foundation
@testable import Slots
import SlotsClient
import Testing

@Suite(.timeLimit(.minutes(1))) struct SlotStoreTests {
    let root = TempRoot()
    var store: SlotStore { SlotStore(root: root.url) }
    var pid: Int32 { getpid() }

    func enqueue(_ pool: String = "xcode", weight: Int = 1, worktree: String = "/r/main", label: String = "job") throws -> HeldTicket {
        try store.enqueue(pool: pool, weight: weight, identity: WorkspaceIdentity(project: "proj", worktree: worktree), label: label, command: ["make", "it"])
    }

    @Test func enqueueAssignsIncreasingSeq() throws {
        let a = try enqueue(), b = try enqueue()
        #expect(a.ticket.seq == 1)
        #expect(b.ticket.seq == 2)
        #expect(a.ticket.pid == pid)
        #expect(a.ticket.pool == "xcode")
        #expect(a.ticket.project == "proj" && a.ticket.worktree == "/r/main" && a.ticket.label == "job" && a.ticket.command == "make it")
        #expect(a.ticket.admittedAt == nil)
        #expect(root.ticketFiles() == ["1-\(pid).json", "2-\(pid).json"])
        let seq = try String(contentsOf: root.url.appending(path: "pools/xcode/seq"), encoding: .utf8)
        #expect(seq.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
        #expect(isLockedElsewhere(root.ticketsDir().appending(path: "1-\(pid).json")))
    }

    @Test func seqSurvivesCorruptSeqFile() throws {
        let a = try enqueue()
        try Data("garbage".utf8).write(to: root.url.appending(path: "pools/xcode/seq"))
        let b = try enqueue()
        #expect(b.ticket.seq > a.ticket.seq)
    }

    @Test func commandIsTruncated() throws {
        let held = try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "l", command: [String(repeating: "x", count: 500)])
        #expect(held.ticket.command.count == Ticket.maxCommandLength)
    }

    @Test func concurrentEnqueuesGetDistinctSeq() async throws {
        let store = self.store
        let held = try await withThrowingTaskGroup(of: HeldTicket.self) { group in
            for _ in 0..<20 {
                group.addTask { try store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "c", command: ["c"]) }
            }
            var all: [HeldTicket] = []
            for try await ticket in group { all.append(ticket) }
            return all
        }
        #expect(Set(held.map(\.ticket.seq)) == Set(1...20))
        #expect(root.ticketFiles().count == 20)
        #expect(try store.snapshot().pools.first?.waiting.map(\.seq) == Array(1...20))
    }

    @Test func releaseDeletesTicket() throws {
        let held = try enqueue()
        held.release()
        held.release()
        #expect(root.ticketFiles().isEmpty)
        #expect(throws: SlotError.released) { try held.tryAdmit(budget: 1, now: Date()) }
    }

    @Test func deinitReleases() throws {
        do { _ = try enqueue() }
        #expect(root.ticketFiles().isEmpty)
    }

    @Test func closedHolderIsStaleAndReclaimed() async throws {
        let crashed = try enqueue()
        _ = try crashed.tryAdmit(budget: 1, now: Date())
        crashed.abandonForTesting()
        #expect(root.ticketFiles() == ["1-\(pid).json"])
        // A waiting job reclaims the crashed holder's slot.
        let next = try enqueue()
        let admission = try next.tryAdmit(budget: 1, now: Date())
        // Diagnostics for a rare failure under load (liveness probe falling back to the pid): what the store and the
        // abandoned ticket's lock looked like.
        let abandoned = root.ticketsDir().appending(path: "1-\(pid).json")
        #expect(admission == .admitted, "admission \(admission); abandoned ticket probe \(probeLock(abandoned)); files \(root.ticketFiles()); snapshot (sweeps, so last) \(String(describing: try? store.snapshot()))")
        #expect(root.ticketFiles() == ["2-\(pid).json"])
        next.abandonForTesting()
        // Eventually: a child forked by a parallel CLI test holds our lock descriptors until its exec.
        #expect(await eventually { (try? store.snapshot().pools.map(\.running)) == [[]] })
        #expect(root.ticketFiles().isEmpty)
    }

    @Test func unparsableLockedCountsAsUnknownRunning() throws {
        let garbage = root.writeTicket("7-4242.json", Data("{not json".utf8))
        let huge = root.writeTicket("8-4243.json", Data(repeating: 0x41, count: 1_000_000))
        let wrongTypes = root.writeTicket("9-4244.json", Data(#"{"seq":"nine","pid":[],"pool":1}"#.utf8))
        let holders = [garbage, huge, wrongTypes].map(ForeignHolder.init)
        // Not named `<seq>-<pid>.json`: not a ticket, left alone.
        root.writeTicket("notes.json", Data("x".utf8))
        let pool = try #require(try store.snapshot().pools.first)
        #expect(pool.running.map(\.seq) == [7, 8, 9])
        for ticket in pool.running {
            #expect(ticket.label == "unknown" && ticket.weight == 1 && ticket.admittedAt != nil && ticket.pool == "xcode")
        }
        #expect(pool.running.first { $0.seq == 7 }?.pid == 4242)
        #expect(pool.waiting.isEmpty)
        // They take budget: a new job waits behind three weight-1 holders.
        let own = try enqueue()
        #expect(own.ticket.seq == 10)
        guard case let .waiting(position, used, _, holding) = try own.tryAdmit(budget: 3, now: Date()) else {
            Issue.record("admitted past unknown holders")
            return
        }
        #expect(position == 1 && used == 3 && holding.count == 3)
        holders.forEach { $0.crash() }
        #expect(try own.tryAdmit(budget: 3, now: Date()) == .admitted)
        #expect(root.ticketFiles() == ["10-\(pid).json", "notes.json"])
    }

    @Test func unparsableUnlockedDeleted() throws {
        root.writeTicket("3-1.json", Data("garbage".utf8))
        root.writeTicket("4-1.json", Data())
        root.writeTicket(".tmp-5-1.json-abc", Data("{}".utf8))
        let snapshot = try store.snapshot()
        #expect(snapshot.pools.map(\.running) == [[]] && snapshot.pools.map(\.waiting) == [[]])
        #expect(root.ticketFiles().isEmpty)
    }

    @Test func lockedTempFileIsKept() throws {
        let temp = root.writeTicket(".tmp-5-1.json-abc", Data("{}".utf8))
        let holder = ForeignHolder(temp)
        defer { holder.crash() }
        let snapshot = try store.snapshot()
        #expect(snapshot.pools.map(\.running) == [[]])
        #expect(root.ticketFiles() == [".tmp-5-1.json-abc"])
    }

    @Test func olderTicketMissingOptionalKeysDecodes() throws {
        let file = root.writeTicket("3-\(pid).json", Data(#"{"seq":3,"pid":\#(pid),"pool":"xcode"}"#.utf8))
        let holder = ForeignHolder(file)
        defer { holder.crash() }
        let waiting = try #require(try store.snapshot().pools.first?.waiting)
        #expect(waiting.count == 1)
        let ticket = try #require(waiting.first)
        #expect(ticket.seq == 3 && ticket.weight == 1 && ticket.label == "" && ticket.formatVersion == 1 && ticket.admittedAt == nil)
    }

    @Test func hostileOptionalValuesFallBack() throws {
        let json = #"{"seq":1,"pid":2,"pool":"xcode","weight":-7,"label":42,"enqueuedAt":"yesterday","admittedAt":17,"command":"\#(String(repeating: "y", count: 400))"}"#
        let ticket = try StoreCoding.decoder().decode(Ticket.self, from: Data(json.utf8))
        #expect(ticket.weight == 1)
        #expect(ticket.label == "")
        #expect(ticket.enqueuedAt == Date(timeIntervalSince1970: 0))
        #expect(ticket.admittedAt == nil)
        #expect(ticket.command.count == Ticket.maxCommandLength)
        #expect(throws: (any Error).self) { try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":-1,"pid":2,"pool":"x"}"#.utf8)) }
        #expect(throws: (any Error).self) { try StoreCoding.decoder().decode(Ticket.self, from: Data(#"[1,2]"#.utf8)) }
    }

    @Test func unknownKeysIgnored() throws {
        let json = #"{"seq":4,"pid":\#(pid),"pool":"xcode","weight":2,"label":"new","future":{"nested":[1,2]},"formatVersion":9}"#
        let holder = ForeignHolder(root.writeTicket("4-\(pid).json", Data(json.utf8)))
        defer { holder.crash() }
        let ticket = try #require(try store.snapshot().pools.first?.waiting.first)
        #expect(ticket.seq == 4 && ticket.weight == 2 && ticket.label == "new" && ticket.formatVersion == 9)
    }

    @Test func ticketRoundTrips() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000.25)
        let ticket = Ticket(seq: 1, pid: 2, pool: "vm", weight: 2, project: "p", worktree: "/w", label: "l", command: "c", enqueuedAt: date, admittedAt: date)
        let decoded = try StoreCoding.decoder().decode(Ticket.self, from: StoreCoding.encoder().encode(ticket))
        #expect(decoded == ticket)
        // Plain (no fractional seconds) ISO 8601 is accepted too.
        let plain = try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"vm","enqueuedAt":"2024-01-02T03:04:05Z"}"#.utf8))
        #expect(plain.enqueuedAt == Date(timeIntervalSince1970: 1_704_164_645))
    }

    /// Encoding a decoded date yields the same text: re-encoding never drifts a stamp a millisecond back (#694).
    @Test func reEncodingADateIsStable() throws {
        let encoder = StoreCoding.encoder()
        let decoder = StoreCoding.decoder()
        let base = 1_794_780_560.0
        for step in 0..<5_000 {
            let date = Date(timeIntervalSince1970: base + Double(step) * 0.000_137)
            let once = try encoder.encode(date)
            let twice = try encoder.encode(decoder.decode(Date.self, from: once))
            #expect(once == twice, "\(String(decoding: once, as: UTF8.self)) -> \(String(decoding: twice, as: UTF8.self))")
            if once != twice { return }
        }
    }

    /// Two stamps within one millisecond keep their order whatever number of round trips each took (#694).
    @Test func stampsWithinOneMillisecondKeepTheirOrder() throws {
        let encoder = StoreCoding.encoder()
        let decoder = StoreCoding.decoder()
        func trip(_ date: Date) throws -> Date { try decoder.decode(Date.self, from: encoder.encode(date)) }
        let started = Date(timeIntervalSince1970: 1_794_780_560.002)
        let enqueued = Date(timeIntervalSince1970: 1_794_780_560.0021)
        #expect(try trip(started) <= trip(trip(enqueued)))
    }

    @Test(arguments: [
        (1_794_780_560.002, "\"2026-11-15T22:09:20.002Z\""),
        (1_794_780_560.0, "\"2026-11-15T22:09:20.000Z\""),
        (1_794_780_560.9996, "\"2026-11-15T22:09:21.000Z\""),
        (-0.25, "\"1969-12-31T23:59:59.750Z\""),
    ])
    func datesEncodeAtTheNearestMillisecond(seconds: Double, text: String) throws {
        let data = try StoreCoding.encoder().encode(Date(timeIntervalSince1970: seconds))
        #expect(String(decoding: data, as: UTF8.self) == text)
    }

    @Test func admissionRewriteKeepsLock() throws {
        let first = try enqueue()
        let now = Date()
        #expect(try first.tryAdmit(budget: 1, now: now) == .admitted)
        #expect(first.ticket.admittedAt != nil)
        #expect(try first.tryAdmit(budget: 1, now: now) == .admitted)
        let file = root.ticketsDir().appending(path: "1-\(pid).json")
        #expect(isLockedElsewhere(file))
        #expect(root.ticketFiles() == ["1-\(pid).json"])
        let other = SlotStore(root: root.url)
        let pool = try #require(try other.snapshot().pools.first)
        #expect(pool.running.map(\.seq) == [1])
        #expect(pool.running.first?.admittedAt != nil)
        let second = try enqueue()
        // Readers fill `lastActivityAt` from the file's mtime; the holder's own copy never has it.
        var seen = first.ticket
        seen.lastActivityAt = SlotStore.modificationDate(file.path)
        #expect(seen.lastActivityAt != nil)
        #expect(try second.tryAdmit(budget: 1, now: now) == .waiting(position: 1, used: 1, budget: 1, holders: [seen]))
        first.release()
        #expect(try second.tryAdmit(budget: 1, now: now) == .admitted)
    }

    /// #686: a ticket admitted while an unexpired priority covers its worktree (minus `exclude`) keeps default QoS.
    @Test func admissionRecordsWhetherAPriorityCoveredTheTicket() throws {
        let now = Date()
        let plain = try enqueue(worktree: "/r/plain")
        #expect(plain.prioritizedAtAdmission == false, "not admitted yet")
        try store.setPriority(worktree: "/r/urgent", until: now.addingTimeInterval(600), exclude: ["/r/urgent/nested"])
        #expect(try plain.tryAdmit(budget: 8, now: now) == .admitted)
        #expect(plain.prioritizedAtAdmission == false)
        let urgent = try enqueue(worktree: "/r/urgent/sub")
        #expect(try urgent.tryAdmit(budget: 8, now: now) == .admitted)
        #expect(urgent.prioritizedAtAdmission == true)
        let nested = try enqueue(worktree: "/r/urgent/nested")
        #expect(try nested.tryAdmit(budget: 8, now: now) == .admitted)
        #expect(nested.prioritizedAtAdmission == false, "excluded")
        let late = try enqueue(worktree: "/r/urgent")
        #expect(try late.tryAdmit(budget: 8, now: now.addingTimeInterval(601)) == .admitted)
        #expect(late.prioritizedAtAdmission == false, "expired")
        try store.clearPriority()
        #expect(try urgent.tryAdmit(budget: 8, now: now) == .admitted)
        #expect(urgent.prioritizedAtAdmission == true, "kept from admission")
    }

    /// `XCSLOT_JOBS` (#682): the weight the other holders ran with at the moment of admission, kept on later calls.
    @Test func admissionRecordsTheWeightRunningAlongside() throws {
        let now = Date()
        let alone = try enqueue()
        #expect(alone.usedAtAdmission == nil, "not admitted yet")
        #expect(try alone.tryAdmit(budget: 4, now: now) == .admitted)
        #expect(alone.usedAtAdmission == 0)
        let heavy = try enqueue(weight: 2)
        #expect(try heavy.tryAdmit(budget: 4, now: now) == .admitted)
        #expect(heavy.usedAtAdmission == 1)
        let third = try enqueue()
        #expect(try third.tryAdmit(budget: 4, now: now) == .admitted)
        #expect(third.usedAtAdmission == 3)
        #expect(try alone.tryAdmit(budget: 4, now: now) == .admitted)
        #expect(alone.usedAtAdmission == 0, "an admitted ticket keeps the value it was admitted with")
        heavy.release()
        #expect(heavy.usedAtAdmission == 1)
    }

    @Test func snapshotOrdersPoolsAndTickets() throws {
        let custom = try enqueue("zeta"), alpha = try enqueue("alpha"), x1 = try enqueue(), x2 = try enqueue(), vm = try enqueue("vm")
        _ = try x1.tryAdmit(budget: 5, now: Date())
        try FileManager.default.createDirectory(at: root.url.appending(path: "pools/Bad_Name"), withIntermediateDirectories: true)
        let snapshot = try store.snapshot()
        #expect(snapshot.pools.map(\.name) == ["vm", "xcode", "alpha", "zeta"])
        let xcode = try #require(snapshot.pools.first { $0.name == "xcode" })
        #expect(xcode.running.map(\.seq) == [1] && xcode.waiting.map(\.seq) == [2])
        #expect(snapshot.pools.first { $0.name == "vm" }?.budget == 2)
        _ = (custom, alpha, x2, vm)
    }

    /// #752: `snapshot()` lists and `tryAdmit` admits the shortest predicted waiter first, from the run history.
    @Test func historyOrdersWaitersShortestFirst() throws {
        let now = Date()
        for (seq, label, run) in [(UInt64(1), "long", 600.0), (2, "short", 20)] {
            try store.history.append(RunRecord(
                pool: "xcode", seq: seq, pid: 1, label: label, command: "c", project: "proj", worktree: "/r/main", weight: 1, budget: 1,
                usedAtAdmission: 0, jobs: 1, cores: 1, enqueuedAt: now.addingTimeInterval(-run), admittedAt: now.addingTimeInterval(-run),
                endedAt: now, exit: 0, cpuSeconds: nil, peakMemoryBytes: nil
            ))
        }
        let long = try enqueue(label: "long"), short = try enqueue(label: "short")
        // Enqueue marks its writer as ratio-ordering (on disk too); an older writer's ticket decodes without it.
        #expect(long.ticket.ratioOrder == true)
        let onDisk = try Data(contentsOf: root.ticketsDir().appending(path: "1-\(pid).json"))
        #expect(try StoreCoding.decoder().decode(Ticket.self, from: onDisk).ratioOrder == true)
        #expect(try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"xcode"}"#.utf8)).ratioOrder == nil)
        #expect(try StoreCoding.decoder().decode(Ticket.self, from: Data(#"{"seq":1,"pid":2,"pool":"xcode","ratioOrder":3}"#.utf8))
            .ratioOrder == nil)
        #expect(try store.snapshot().pools.first?.waiting.map(\.label) == ["short", "long"])
        #expect(try long.tryAdmit(budget: 1, now: Date()) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        #expect(try short.tryAdmit(budget: 1, now: Date()) == .admitted)
    }

    @Test func snapshotNeverCreatesALock() throws {
        let poolDir = root.url.appending(path: "pools/xcode")
        try FileManager.default.createDirectory(at: poolDir.appending(path: "tickets"), withIntermediateDirectories: true)
        let lock = poolDir.appending(path: ".lock")
        #expect(try store.snapshot().pools.map(\.name) == ["xcode"])
        #expect(try store.snapshot().pools.first?.running.isEmpty == true)
        #expect(!FileManager.default.fileExists(atPath: lock.path))
        // Once someone enqueued, the lock exists and snapshot uses it as before.
        let held = try enqueue()
        #expect(FileManager.default.fileExists(atPath: lock.path))
        #expect(try store.snapshot().pools.first?.waiting.count == 1)
        held.release()
    }

    @Test func snapshotWithoutLockSweepsNothing() throws {
        let tickets = root.ticketsDir()
        try FileManager.default.createDirectory(at: tickets, withIntermediateDirectories: true)
        let dead = tickets.appending(path: "1-99999.json"), temp = tickets.appending(path: ".tmp-x")
        try Data("{}".utf8).write(to: dead)
        try Data("x".utf8).write(to: temp)
        let pool = try #require(try store.snapshot().pools.first)
        #expect(pool.running.isEmpty && pool.waiting.isEmpty && pool.priority == nil)
        #expect(root.ticketFiles() == [".tmp-x", "1-99999.json"])
        #expect(!FileManager.default.fileExists(atPath: root.url.appending(path: "pools/xcode/.lock").path))
    }

    @Test func snapshotSkipsAPoolDirDeletedUnderIt() throws {
        let held = try enqueue()
        held.release()
        try FileManager.default.removeItem(at: root.url.appending(path: "pools"))
        #expect(try store.snapshot() == StoreSnapshot(pools: []))
        #expect(!FileManager.default.fileExists(atPath: root.url.appending(path: "pools").path))
    }

    @Test func existingLockNeverCreatesTheFile() throws {
        let path = root.url.appending(path: "nolock").path
        #expect(try FileLock.withExistingLock(at: path) { 1 } == nil)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func emptyRootSnapshotIsEmpty() throws {
        #expect(try SlotStore(root: root.url.appending(path: "missing")).snapshot() == StoreSnapshot(pools: []))
    }

    @Test(.timeLimit(.minutes(1))) func pidAliveLiveness() async throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { if sleeper.isRunning { sleeper.terminate() } }
        let sleeperPID = sleeper.processIdentifier
        let json = #"{"seq":1,"pid":\#(sleeperPID),"pool":"xcode","label":"sleeper"}"#
        root.writeTicket("1-\(sleeperPID).json", Data(json.utf8)) // unlocked: only pid liveness keeps it
        let store = SlotStore(root: root.url, liveness: .pidAlive)
        #expect(try store.snapshot().pools.first?.waiting.map(\.label) == ["sleeper"])
        sleeper.terminate()
        // Bounded, async: `waitUntilExit()` would block a cooperative thread and ignore the time limit.
        try #require(await eventually { !sleeper.isRunning }, "sleeper still running after SIGTERM")
        #expect(try store.snapshot().pools.first?.waiting == [])
        // A dead waiter is left for a mutating sweep, which records its place (#1008).
        #expect(root.ticketFiles() == ["1-\(sleeperPID).json"])
        _ = try store.reapOverdue(pool: "xcode")
        #expect(root.ticketFiles().isEmpty)
        // Under `.flock` the same unlocked file would have been stale right away.
        root.writeTicket("2-\(sleeperPID).json", Data(json.utf8))
        #expect(try SlotStore(root: root.url).snapshot().pools.first?.waiting == [])
    }

    @Test func budgetPrecedence() throws {
        let config = #"{"pools":{"xcode":{"budget":3},"vm":{"budget":0},"zz":{"budget":5},"flag":{"budget":true},"str":{"budget":"9"}}}"#
        try Data(config.utf8).write(to: root.url.appending(path: "config.json"))
        #expect(store.budget(pool: "xcode", environment: ["XCSLOT_BUDGET": "7"]) == 7)
        #expect(store.budget(pool: "xcode", environment: ["XCSLOT_BUDGET": "0"]) == 1)
        #expect(store.budget(pool: "xcode", environment: ["XCSLOT_BUDGET": "-2"]) == 1)
        #expect(store.budget(pool: "xcode", environment: ["XCSLOT_BUDGET": "abc"]) == 3)
        #expect(store.budget(pool: "xcode", environment: ["XCSLOT_VM_BUDGET": "9"]) == 3)
        #expect(store.budget(pool: "xcode", environment: [:]) == 3)
        #expect(store.budget(pool: "vm", environment: [:]) == 1)
        #expect(store.budget(pool: "vm", environment: ["XCSLOT_VM_BUDGET": "4"]) == 4)
        #expect(store.budget(pool: "zz", environment: ["XCSLOT_BUDGET": "8"]) == 5)
        #expect(store.budget(pool: "flag", environment: [:]) == 1)
        #expect(store.budget(pool: "str", environment: [:]) == 1)
        #expect(store.budget(pool: "other", environment: [:]) == 1)

        try Data("{corrupt".utf8).write(to: root.url.appending(path: "config.json"))
        let expected = PoolConfig.defaultBudget(pool: "xcode", cores: PoolConfig.cores())
        #expect(store.budget(pool: "xcode", environment: [:]) == expected)
        #expect(store.budget(pool: "vm", environment: [:]) == 2)
        try FileManager.default.removeItem(at: root.url.appending(path: "config.json"))
        #expect(store.budget(pool: "xcode", environment: [:]) == expected)
    }

    /// #683: one heavy job (clean build, whole test run) keeps ~6-10 cores busy; throughput flattens at ~cores/6 of them.
    @Test func defaultBudgets() {
        #expect(PoolConfig.defaultBudget(pool: "xcode", cores: 18) == 3)  // M5 Pro, the benchmarked Mac
        #expect(PoolConfig.defaultBudget(pool: "xcode", cores: 12) == 2)
        #expect(PoolConfig.defaultBudget(pool: "xcode", cores: 8) == 2)
        #expect(PoolConfig.defaultBudget(pool: "xcode", cores: 0) == 2)
        #expect(PoolConfig.defaultBudget(pool: "xcode", cores: 21) == 4)  // 3.5 rounds up
        #expect(PoolConfig.defaultBudget(pool: "xcode", cores: 32) == 5)
        #expect(PoolConfig.defaultBudget(pool: "vm", cores: 32) == 2)
        #expect(PoolConfig.defaultBudget(pool: "other", cores: 32) == 1)
        #expect(PoolConfig.defaultBudget(pool: "screen", cores: 32) == 1)
        for cores in [2, 18, 32] { #expect(PoolConfig.defaultBudget(pool: "tests", cores: cores) == 2) }
        // #1562: the `vm` seat around it is the limit.
        #expect(PoolConfig.defaultBudget(pool: "vm-tests", cores: 2) == PoolConfig.maxBudget)
        #expect(PoolConfig.cores() == ProcessInfo.processInfo.activeProcessorCount)
    }

    @Test func defaultRoot() {
        #expect(SlotStore.defaultRoot(environment: ["XCSLOT_HOME": "/tmp/xs"]).path == "/tmp/xs/v1")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(SlotStore.defaultRoot(environment: [:]).path == "\(home)/Library/Application Support/xcslot/v1")
        #expect(SlotStore.defaultRoot(environment: ["XCSLOT_HOME": ""]).path == "\(home)/Library/Application Support/xcslot/v1")
    }

    @Test(arguments: ["", "../x", "..", ".", "X", "a/b", "a b", "xc_ode", "/abs", "x\u{0}", "ü", String(repeating: "a", count: 65)])
    func invalidPoolNameThrows(name: String) throws {
        #expect(throws: SlotError.invalidPool(name)) {
            try store.enqueue(pool: name, weight: 1, identity: testIdentity, label: "l", command: [])
        }
        #expect(!FileManager.default.fileExists(atPath: root.url.appending(path: "x").path))
        #expect(!FileManager.default.fileExists(atPath: root.url.appending(path: "pools").path))
    }

    @Test func validPoolNames() {
        for name in ["xcode", "vm", "a-1", "0", String(repeating: "a", count: 64)] { #expect(PoolConfig.isValidPoolName(name)) }
    }

    @Test func nonPositiveWeightClampsToOne() throws {
        #expect(try enqueue(weight: 0).ticket.weight == 1)
        #expect(try enqueue(weight: -3).ticket.weight == 1)
    }

    @Test func priorityWrittenForAllPools() throws {
        let vmJob = try enqueue("vm"), custom = try enqueue("custom")
        let until = Date().addingTimeInterval(600)
        try store.setPriority(worktree: "/r/b", until: until)
        for pool in ["vm", "custom", "xcode"] {
            let data = try Data(contentsOf: root.url.appending(path: "pools/\(pool)/priority"))
            let priority = try StoreCoding.decoder().decode(Priority.self, from: data)
            #expect(priority.worktree == "/r/b")
            #expect(abs(priority.until.timeIntervalSince(until)) < 0.01)
        }
        let snapshot = try store.snapshot()
        #expect(snapshot.pools.map(\.name) == ["vm", "xcode", "custom"])
        #expect(snapshot.pools.allSatisfy { $0.priority?.worktree == "/r/b" })
        try store.clearPriority()
        for pool in ["vm", "custom", "xcode"] {
            #expect(!FileManager.default.fileExists(atPath: root.url.appending(path: "pools/\(pool)/priority").path))
        }
        try store.clearPriority()
        _ = (vmJob, custom)
    }

    @Test func priorityReordersAdmission() throws {
        let a = try enqueue(worktree: "/r/a"), b = try enqueue(worktree: "/r/b/sub")
        try store.setPriority(worktree: "/r/b", until: Date().addingTimeInterval(60))
        #expect(try a.tryAdmit(budget: 1, now: Date()) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        #expect(try b.tryAdmit(budget: 1, now: Date()) == .admitted)
        #expect(try store.snapshot().pools.first?.waiting.map(\.seq) == [1])
    }

    @Test func priorityExcludeRoundTripsAndKeepsNestedWorktreesInLine() throws {
        let nested = try enqueue(worktree: "/r/.wt/x"), plain = try enqueue(worktree: "/r/b")
        try store.setPriority(worktree: "/r", until: Date().addingTimeInterval(60), exclude: ["/r/.wt/x"])
        #expect(try store.snapshot().pools.first?.priority?.exclude == ["/r/.wt/x"])
        #expect(try nested.tryAdmit(budget: 1, now: Date()) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        #expect(try plain.tryAdmit(budget: 1, now: Date()) == .admitted)
        // Without an exclude the key is left out (older readers see the v1 format they know).
        try store.setPriority(worktree: "/r", until: Date().addingTimeInterval(60))
        let data = try Data(contentsOf: root.url.appending(path: "pools/xcode/priority"))
        #expect(!String(decoding: data, as: UTF8.self).contains("exclude"))
    }

    @Test func priorityExpires() throws {
        let a = try enqueue(worktree: "/r/a"), b = try enqueue(worktree: "/r/b")
        try store.setPriority(worktree: "/r/b", until: Date().addingTimeInterval(-1))
        #expect(try b.tryAdmit(budget: 1, now: Date()) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        #expect(try a.tryAdmit(budget: 1, now: Date()) == .admitted)
    }

    @Test func corruptPriorityIgnored() throws {
        let a = try enqueue(worktree: "/r/a"), b = try enqueue(worktree: "/r/b")
        try Data(#"{"worktree":5}"#.utf8).write(to: root.url.appending(path: "pools/xcode/priority"))
        #expect(try store.snapshot().pools.first?.priority == nil)
        #expect(try b.tryAdmit(budget: 1, now: Date()) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        _ = a
    }

    @Test func changesStreamFiresOnEnqueue() async throws {
        let held = try enqueue()
        let counter = Counter()
        let stream = held.changes(tick: .seconds(3600))
        let task = Task { for await _ in stream { counter.increment() } }
        defer { task.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(counter.value == 0)
        let other = try enqueue()
        #expect(await eventually { counter.value > 0 })
        let afterEnqueue = counter.value
        try store.setPriority(worktree: "/r/x", until: Date().addingTimeInterval(60))
        #expect(await eventually { counter.value > afterEnqueue })
        _ = other
    }

    @Test func changesStreamFiresOnBudgetWrite() async throws {
        let held = try enqueue()
        let counter = Counter()
        let stream = held.changes(tick: .seconds(3600))
        let task = Task { for await _ in stream { counter.increment() } }
        defer { task.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(counter.value == 0)
        try store.setBudget(pool: "xcode", budget: 3)
        #expect(await eventually { counter.value > 0 })
    }

    @Test func changesStreamTicks() async throws {
        let held = try enqueue()
        let counter = Counter()
        let stream = held.changes(tick: .milliseconds(50))
        let task = Task { for await _ in stream { counter.increment() } }
        defer { task.cancel() }
        #expect(await eventually { counter.value >= 2 })
    }
}
