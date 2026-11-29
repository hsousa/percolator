import Darwin
import Foundation
@testable import Slots
import SlotsClient
import Testing

/// Failure paths: I/O errors never make a live ticket look stale, temp leftovers are swept, watchers clean up.
@Suite(.timeLimit(.minutes(1))) struct SlotStoreHardeningTests {
    let root = TempRoot()
    var store: SlotStore { SlotStore(root: root.url) }
    var pid: Int32 { getpid() }

    func enqueue(worktree: String = "/r/main") throws -> HeldTicket {
        try store.enqueue(pool: "xcode", weight: 1, identity: WorkspaceIdentity(project: "p", worktree: worktree), label: "j", command: ["c"])
    }

    /// Unopenable (EACCES) falls back to the file name's pid: here this process, which holds it.
    @Test func unreadableHeldTicketIsKeptAndCounted() throws {
        let json = #"{"seq":3,"pid":\#(pid),"pool":"xcode","label":"secret"}"#
        let file = root.writeTicket("3-\(pid).json", Data(json.utf8))
        let holder = ForeignHolder(file)
        defer { holder.crash() }
        #expect(chmod(file.path, 0) == 0)
        defer { chmod(file.path, 0o644) }
        let pool = try #require(try store.snapshot().pools.first)
        #expect(pool.running.map(\.seq) == [3])
        #expect(pool.running.first?.label == "unknown")
        #expect(root.ticketFiles() == ["3-\(pid).json"])
        #expect(try Liveness.flock.isLive(path: file.path, pid: pid))
    }

    /// An unopenable ticket whose owner pid is gone is stale: it must not hold its slot forever.
    @Test func unreadableTicketOfADeadPidIsSwept() throws {
        // Above macOS's pid_max (99998): never a live process.
        let dead: Int32 = 99_999
        #expect(kill(dead, 0) == -1 && errno == ESRCH)
        let json = #"{"seq":4,"pid":99999,"pool":"xcode","label":"secret"}"#
        let file = root.writeTicket("4-99999.json", Data(json.utf8))
        #expect(chmod(file.path, 0) == 0)
        defer { chmod(file.path, 0o644) }
        #expect(try !Liveness.flock.isLive(path: file.path, pid: dead))
        let pool = try #require(try store.snapshot().pools.first)
        #expect(pool.running.isEmpty && pool.waiting.isEmpty)
        #expect(root.ticketFiles().isEmpty)
    }

    @Test func missingTicketIsNotLive() throws {
        #expect(try !Liveness.flock.isLive(path: root.url.appending(path: "nope.json").path, pid: 1))
    }

    @Test func unreadableTicketsDirThrows() throws {
        let held = try enqueue()
        let dir = root.ticketsDir().path
        #expect(chmod(dir, 0) == 0)
        defer { chmod(dir, 0o755) }
        #expect(throws: (any Error).self) { try store.snapshot() }
        #expect(throws: (any Error).self) { try held.tryAdmit(budget: 1, now: Date()) }
        #expect(throws: (any Error).self) { try enqueue() }
        chmod(dir, 0o755)
        #expect(try held.tryAdmit(budget: 1, now: Date()) == .admitted)
    }

    @Test func tryLockOnlyWouldBlockMeansHeld() throws {
        #expect(try FileLock.classifyTryLockFailure(EWOULDBLOCK) == false)
        #expect(try FileLock.classifyTryLockFailure(EAGAIN) == false)
        for code in [EOPNOTSUPP, ENOLCK, EBADF] {
            #expect(throws: SlotError.system("flock", code)) { try FileLock.classifyTryLockFailure(code) }
        }
        #expect(throws: SlotError.system("flock", EBADF)) { try FileLock.tryLock(-1) }
    }

    @Test func seqExhaustedThrows() throws {
        let poolDir = root.url.appending(path: "pools/xcode")
        try FileManager.default.createDirectory(at: poolDir, withIntermediateDirectories: true)
        try Data("\(UInt64.max)\n".utf8).write(to: poolDir.appending(path: "seq"))
        #expect(throws: SlotError.seqExhausted("xcode")) { try enqueue() }
        #expect(root.ticketFiles().isEmpty)
    }

    @Test func staleTempFilesSweptInPoolDirAndRoot() throws {
        try enqueue().release()
        let poolDir = root.url.appending(path: "pools/xcode")
        let stalePool = poolDir.appending(path: ".tmp-seq-dead")
        let livePool = poolDir.appending(path: ".tmp-priority-live")
        try Data("1".utf8).write(to: stalePool)
        try Data("1".utf8).write(to: livePool)
        let poolHolder = ForeignHolder(livePool)
        defer { poolHolder.crash() }
        _ = try store.snapshot()
        #expect(!FileManager.default.fileExists(atPath: stalePool.path))
        #expect(FileManager.default.fileExists(atPath: livePool.path))

        let staleRoot = root.url.appending(path: ".tmp-sims.json-dead")
        let liveRoot = root.url.appending(path: ".tmp-sims.json-live")
        try Data("[]".utf8).write(to: staleRoot)
        try Data("[]".utf8).write(to: liveRoot)
        let rootHolder = ForeignHolder(liveRoot)
        defer { rootHolder.crash() }
        try store.sims.register(udid: "A", worktree: "/r/a")
        #expect(!FileManager.default.fileExists(atPath: staleRoot.path))
        #expect(FileManager.default.fileExists(atPath: liveRoot.path))
    }

    @Test func staleWaitingHeadReclaimedLetsNextIn() throws {
        let head = try enqueue(), next = try enqueue()
        #expect(try next.tryAdmit(budget: 1, now: Date()) == .waiting(position: 2, used: 0, budget: 1, holders: []))
        head.abandonForTesting()
        #expect(try next.tryAdmit(budget: 1, now: Date()) == .admitted)
        #expect(root.ticketFiles() == ["2-\(pid).json"])
    }

    @Test func cancellingChangesRunsCancelHandlers() async throws {
        let held = try enqueue()
        let cancelled = Counter()
        let stream = held.changes(tick: .seconds(3600)) { cancelled.increment() }
        let task = Task { for await _ in stream {} }
        try await Task.sleep(for: .milliseconds(100))
        #expect(cancelled.value == 0)
        task.cancel()
        // Three directory watches (tickets, pool, store root) + the timer.
        #expect(await eventually { cancelled.value == 4 })
    }

    @Test func droppingChangesRunsCancelHandlers() async throws {
        let held = try enqueue()
        let cancelled = Counter()
        do {
            let stream = held.changes(tick: .seconds(3600)) { cancelled.increment() }
            _ = stream
        }
        #expect(await eventually { cancelled.value == 4 })
    }

    @Test func releaseWhileChangesActive() async throws {
        let held = try enqueue()
        let events = Counter(), cancelled = Counter()
        let stream = held.changes(tick: .seconds(3600)) { cancelled.increment() }
        let task = Task { for await _ in stream { events.increment() } }
        try await Task.sleep(for: .milliseconds(100))
        held.release()
        #expect(await eventually { events.value > 0 })
        let afterRelease = events.value
        let other = try enqueue()
        #expect(await eventually { events.value > afterRelease })
        task.cancel()
        #expect(await eventually { cancelled.value == 4 })
        other.release()
    }

    /// `readdir` returns NULL both at the end and on error; only errno tells them apart, so a failing read must throw
    /// rather than look like a short (or empty) pool.
    @Test func readdirErrorThrows() throws {
        let held = try enqueue()
        defer { held.release() }
        var calls = 0
        #expect(throws: SlotError.system("readdir \(root.ticketsDir().path)", EIO)) {
            try StoreFiles.list(root.ticketsDir()) { stream in
                calls += 1
                if calls == 1 { return readdir(stream) }
                errno = EIO
                return nil
            }
        }
    }

    @Test func readdirEndClearsStaleErrno() throws {
        let held = try enqueue()
        defer { held.release() }
        // A stale errno from an earlier call must not count as a failure at the end of the directory.
        errno = EIO
        #expect(try StoreFiles.list(root.ticketsDir()).count == 1)
    }
}
