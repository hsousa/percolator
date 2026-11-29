import Foundation
@testable import Slots
import SlotsClient
import Testing

/// A `build.db` locked by a build outside xcslot (#1009) holds the tickets on its folder like a running ticket would.
@Suite(.timeLimit(.minutes(1)))
struct OutsideBuildTests {
    static let now = AdmissionTests.now
    static let folder = BuildFolderTests.folder
    static let held = [OutsideBuildTests.folder: Int32(77)]

    static func ticket(_ seq: UInt64, folder: String? = OutsideBuildTests.folder, admitted: Double? = nil, waited: Double? = nil) -> Ticket {
        BuildFolderTests.ticket(seq, folder: folder, admitted: admitted, waited: waited)
    }

    static func decide(_ own: Ticket, _ live: [Ticket], budget: Int, memory: MemoryPressure = .normal) -> AdmissionResult {
        Admission.decide(own: own, live: live, budget: budget, priority: nil, now: now, memory: memory, outside: held)
    }

    // MARK: Admission

    @Test func anOutsideHeldFolderWaitsEvenInAnEmptyPool() {
        let own = Self.ticket(1)
        let expected = AdmissionResult.waitingForOutsideBuild(folder: Self.folder, pid: 77)
        #expect(Self.decide(own, [own], budget: 4) == expected)
        // Before the memory gate: memory freeing would not admit it.
        let other = Self.ticket(2, folder: nil, admitted: -60)
        #expect(Self.decide(own, [other, own], budget: 4, memory: .warn) == expected)
        #expect(Self.decide(Self.ticket(3, folder: "/dd/Other"), [Self.ticket(3, folder: "/dd/Other")], budget: 1) == .admitted)
    }

    @Test func aRunningTicketOnTheFolderIsNamedFirst() {
        // Our holder's own build locks the database.
        let holder = Self.ticket(1, admitted: -60), own = Self.ticket(2)
        #expect(Self.decide(own, [holder, own], budget: 4) == .waitingForFolder(folder: Self.folder, holder: holder))
    }

    @Test func anOutsideHeldWaiterTakesNoBudgetAndNeverStopsBackfill() {
        let running = Self.ticket(1, folder: nil, admitted: -60)
        let aged = Self.ticket(2, waited: Admission.agingThreshold + 1), behind = Self.ticket(3, folder: "/dd/Other")
        #expect(Self.decide(behind, [running, aged, behind], budget: 2) == .admitted)
        // Two waiters on it: both name the outside build, not each other.
        let second = Self.ticket(4)
        #expect(Self.decide(second, [aged, second], budget: 4) == .waitingForOutsideBuild(folder: Self.folder, pid: 77))
    }

    // MARK: Snapshot

    @Test func snapshotNamesTheOutsideHoldNotMemory() {
        let own = Self.ticket(2), free = Self.ticket(3, folder: nil), running = Self.ticket(1, folder: nil, admitted: -60)
        let pool = StoreSnapshot.Pool(name: "xcode", budget: 3, running: [running], waiting: [own, free], memory: .warn, outsideHolds: Self.held)
        #expect(pool.outsideHold(own) == 77)
        #expect(pool.outsideHold(free) == nil)
        #expect(pool.outsideHold(running) == nil)
        #expect(pool.folderHold(own, now: Self.now) == nil)
        #expect(pool.memoryHold(own, now: Self.now) == nil)
        #expect(pool.memoryHold(free, now: Self.now) == .warn)
    }

    @Test func aRunningHolderWinsInTheSnapshot() {
        let holder = Self.ticket(1, admitted: -60), own = Self.ticket(2)
        let pool = StoreSnapshot.Pool(name: "xcode", budget: 3, running: [holder], waiting: [own], outsideHolds: Self.held)
        #expect(pool.outsideHold(own) == nil)
        #expect(pool.folderHold(own, now: Self.now) == holder)
    }

    @Test func outsideHoldsDecodeTolerantly() throws {
        let base = #"{"name":"xcode","budget":1,"running":[],"waiting":[]"#
        let decoder = JSONDecoder()
        #expect(try decoder.decode(StoreSnapshot.Pool.self, from: Data((base + "}").utf8)).outsideHolds == nil)
        #expect(try decoder.decode(StoreSnapshot.Pool.self, from: Data((base + #","outsideHolds":"x"}"#).utf8)).outsideHolds == nil)
        let pool = try decoder.decode(StoreSnapshot.Pool.self, from: Data((base + #","outsideHolds":{"/dd/A":5}}"#).utf8))
        #expect(pool.outsideHolds == ["/dd/A": 5])
    }

    @Test func theStoreProbesOnlyWaitingFolders() throws {
        let root = TempRoot()
        let store = SlotStore(root: root.url)
        let running = try Self.enqueue(store, folder: "/dd/Running")
        #expect(try running.tryAdmit(budget: 2, now: Date(), buildLock: { _ in nil }) == .admitted)
        let waiting = try Self.enqueue(store, folder: Self.folder)
        var probed: [String] = []
        let pool = try #require(try store.snapshot(environment: [:], buildLock: { probed.append($0); return 77 }).pools.first)
        #expect(probed == [Self.folder])
        #expect(pool.outsideHolds == [Self.folder: 77])
        waiting.release()
        running.release()
    }

    // MARK: Store admission

    @Test func admitsOnceTheOutsideLockIsGoneAndProbesOutsideThePoolLock() throws {
        let root = TempRoot()
        let store = SlotStore(root: root.url)
        let held = try Self.enqueue(store, folder: Self.folder)
        let lock = root.url.appending(path: "pools/xcode/.lock").path
        var free: [Bool] = []
        let busy = try held.tryAdmit(budget: 1, now: Date(), buildLock: { _ in
            // Polled: a child forked by a parallel CLI test holds our fds (a just-released lock too) until its exec.
            free.append((try? FileLock.withLock(at: lock, waitingAtMost: 2) { true }) == true)
            return 77
        })
        #expect(busy == .waitingForOutsideBuild(folder: Self.folder, pid: 77))
        #expect(free == [true])
        #expect(try held.tryAdmit(budget: 1, now: Date(), buildLock: { _ in nil }) == .admitted)
        held.release()
    }

    static func enqueue(_ store: SlotStore, folder: String) throws -> HeldTicket {
        try store.enqueue(
            pool: "xcode", weight: 1, identity: WorkspaceIdentity(project: "p", worktree: "/w"), label: "l", command: ["true"],
            buildFolder: folder
        )
    }

    // MARK: Wait line

    @Test func waitLineNamesTheOutsideBuild() {
        let result = AdmissionResult.waitingForOutsideBuild(folder: Self.folder, pid: 77)
        #expect(WaitMessage.render(pool: "xcode", result: result, now: Self.now)
            == "xcslot: waiting: /dd/Percolator-abc in use by a build outside xcslot (pid 77)")
        var reporter = WaitReporter(pool: "xcode")
        #expect(reporter.line(for: result, now: Self.now) != nil)
        #expect(reporter.line(for: result, now: Self.now.addingTimeInterval(30)) == nil)
        #expect(reporter.line(for: .waitingForOutsideBuild(folder: Self.folder, pid: 78), now: Self.now) != nil)
        // A ticket whose seq equals the pid is not the same holder.
        #expect(reporter.line(for: .waitingForFolder(folder: Self.folder, holder: Self.ticket(78)), now: Self.now) != nil)
    }

    // MARK: Probe

    /// A lock released between two probes of one database must not be probed twice.
    @Test func eachDatabaseIsProbedOnceAndAReleaseCannotTrap() {
        var probed: [String] = []
        let pid = BuildLock.holder(folder: "/dd") { path in
            probed.append(path)
            return probed.filter { $0 == path }.count == 1 && path == "/dd/build.db" ? 77 : nil
        }
        #expect(pid == 77)
        #expect(probed == ["/dd/" + BuildState.swiftBuildDatabase, "/dd/build.db"])
    }

    @Test func theProbeFailsOpen() throws {
        let root = TempRoot()
        let folder = root.url.appending(path: "dd").path
        #expect(BuildLock.holder(folder: folder) == nil)
        let database = folder + "/" + BuildState.xcodeBuildDatabase
        // A directory, a FIFO (opening one must not block) and an unreadable file in the database's place.
        try FileManager.default.createDirectory(atPath: database, withIntermediateDirectories: true)
        #expect(BuildLock.holder(folder: folder) == nil)
        try FileManager.default.removeItem(atPath: database)
        #expect(mkfifo(database, 0o600) == 0)
        #expect(BuildLock.holder(folder: folder) == nil)
        try FileManager.default.removeItem(atPath: database)
        FileManager.default.createFile(atPath: database, contents: Data(), attributes: [.posixPermissions: 0])
        #expect(BuildLock.holder(folder: folder) == nil)
    }
}
