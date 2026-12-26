import Darwin
import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct DeviceStoreTests {
    let root = TempRoot()
    var store: DeviceStore { DeviceStore(root: root.url) }

    func claim(_ udid: String = "", pid: Int32 = 7, label: String = "job") -> DeviceClaim {
        DeviceClaim(udid: udid, pid: pid, label: label, project: "proj", worktree: "/r/main", since: Date())
    }

    @Test func secondAcquirerWaitsAndGivesUpNamingTheHolder() async throws {
        let first = try await store.acquire(udids: ["A"], claim: claim(label: "first"), deadline: .now) { _ in }
        guard case .acquired(let lease) = first else { Issue.record("not acquired: \(first)"); return }
        #expect(lease.udids == ["A"])
        #expect(store.holder(udid: "A")?.label == "first")

        var lines: [String] = []
        let second = try await store.acquire(udids: ["A"], claim: claim(label: "second"), deadline: .now) { lines.append($0) }
        guard case .gaveUp(let udid, let holder) = second else { Issue.record("not gave up: \(second)"); return }
        #expect(udid == "A")
        #expect(holder?.label == "first")
        #expect(lines.count == 1, "one line per holder change: \(lines)")
        #expect(lines.first?.contains("waiting for device A") == true)
        #expect(try store.snapshot().first?.waiting.isEmpty == true, "wait record removed on give-up")

        lease.release()
        let third = try await store.acquire(udids: ["A"], claim: claim(label: "third"), deadline: .now + .seconds(5)) { _ in }
        guard case .acquired(let again) = third else { Issue.record("not acquired after release"); return }
        #expect(store.holder(udid: "A")?.label == "third", "claim rewritten, not appended")
        again.release()
    }

    /// #1612: the id is the same for as long as one lease lasts, its slot wait included, and another for the next.
    @Test func eachLeaseHasItsOwnIDAndSaysWhetherItsRunStarted() async throws {
        #expect(store.holder(udid: "A") == nil)
        var ids: [String] = []
        for pid: Int32 in [7, 8] {
            var queued = claim(pid: pid)
            queued.queued = true
            guard case .acquired(let lease) = try await store.acquire(udids: ["A", "B"], claim: queued, deadline: .now + .seconds(5), report: { _ in })
            else { Issue.record("not acquired"); return }
            let waiting = try #require(store.holder(udid: "A"))
            #expect(waiting.queued == true)
            lease.started()
            let running = try #require(store.holder(udid: "A"))
            #expect(running.queued == nil && store.holder(udid: "B")?.queued == nil)
            #expect(DeviceStore.leaseID(running) == DeviceStore.leaseID(waiting))
            ids.append(DeviceStore.leaseID(running))
            lease.release()
            lease.started()
        }
        #expect(ids[0].hasPrefix("7-") && ids[1].hasPrefix("8-"))
    }

    @Test func waiterProceedsWhenTheHolderGoes() async throws {
        let lockFile = root.url.appending(path: "devices/A.lock")
        try FileManager.default.createDirectory(at: lockFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lockFile.path, contents: nil)
        let foreign = ForeignHolder(lockFile)
        let store = store, claim = claim()
        async let waiter = store.acquire(udids: ["A"], claim: claim, deadline: .now + .seconds(20), poll: .milliseconds(20)) { _ in }
        #expect(await eventually { (try? store.snapshot().first?.waiting.count) == 1 }, "the wait shows in the snapshot")
        foreign.crash()
        guard case .acquired(let lease) = try await waiter else { Issue.record("not acquired"); return }
        #expect(try store.snapshot().first?.waiting.isEmpty == true)
        lease.release()
    }

    @Test func severalDevicesAreAllHeldAndReleased() async throws {
        let result = try await store.acquire(udids: ["A", "B"], claim: claim(), deadline: .now) { _ in }
        guard case .acquired(let lease) = result else { Issue.record("not acquired"); return }
        #expect(isLockedElsewhere(root.url.appending(path: "devices/A.lock")))
        #expect(isLockedElsewhere(root.url.appending(path: "devices/B.lock")))
        #expect(try store.snapshot().map(\.udid) == ["A", "B"])
        lease.release()
        // A child forked by a parallel CLI test holds copies of our fds until its exec: "released" is eventual.
        #expect(await eventually { !isLockedElsewhere(root.url.appending(path: "devices/A.lock")) })
        #expect(await eventually { (try? store.snapshot().isEmpty) == true }, "free lock files are not listed")
    }

    @Test func giveUpOnTheSecondDeviceReleasesTheFirst() async throws {
        let hold = try await store.acquire(udids: ["B"], claim: claim(), deadline: .now) { _ in }
        guard case .acquired(let lease) = hold else { Issue.record("not acquired"); return }
        let result = try await store.acquire(udids: ["A", "B"], claim: claim(), deadline: .now) { _ in }
        guard case .gaveUp(let udid, _) = result else { Issue.record("not gave up"); return }
        #expect(udid == "B")
        #expect(await eventually { !isLockedElsewhere(root.url.appending(path: "devices/A.lock")) }, "a forked child may hold it until its exec")
        lease.release()
    }

    @Test func snapshotIsReadOnlyAndSkipsDeadWaiters() throws {
        #expect(try store.snapshot().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.url.appending(path: "devices").path))
        let waits = root.url.appending(path: "devices/waits")
        try FileManager.default.createDirectory(at: waits, withIntermediateDirectories: true)
        let data = try StoreCoding.encoder().encode(claim("A"))
        try data.write(to: waits.appending(path: "A.7.dead.json"))
        try Data("garbage".utf8).write(to: waits.appending(path: "B.8.x.json"))
        #expect(try store.snapshot().isEmpty, "unlocked wait records are a dead waiter's")
    }

    @Test func lockIOFailureThrowsAndReleasesWhatWasTaken() async throws {
        let first = try await store.acquire(udids: ["A"], claim: claim(), deadline: .now) { _ in }
        guard case .acquired(let lease) = first else { Issue.record("not acquired"); return }
        lease.release()
        // A child forked by a parallel CLI test may hold A's fd until its exec: with deadline .now the next acquire
        // would give up on A before ever reaching B.
        #expect(await eventually { !isLockedElsewhere(root.url.appending(path: "devices/A.lock")) })
        // B's lock file can't be opened (a directory there): the throw must also release A.
        try FileManager.default.createDirectory(at: root.url.appending(path: "devices/B.lock"), withIntermediateDirectories: true)
        await #expect(throws: SlotError.self) { try await store.acquire(udids: ["A", "B"], claim: claim(), deadline: .now) { _ in } }
        #expect(await eventually { !isLockedElsewhere(root.url.appending(path: "devices/A.lock")) }, "a forked child may hold it until its exec")
    }

    @Test func cancelledWaitThrowsAndCleansUp() async throws {
        let hold = try await store.acquire(udids: ["B"], claim: claim(), deadline: .now) { _ in }
        guard case .acquired(let lease) = hold else { Issue.record("not acquired"); return }
        defer { lease.release() }
        let store = store, claim = claim()
        let waiter = Task { try await store.acquire(udids: ["A", "B"], claim: claim, deadline: .now + .seconds(30)) { _ in } }
        #expect(await eventually { (try? store.snapshot().first { $0.udid == "B" }?.waiting.count) == 1 })
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(try store.snapshot().first { $0.udid == "B" }?.waiting.isEmpty == true, "wait record removed")
        #expect(await eventually { !isLockedElsewhere(root.url.appending(path: "devices/A.lock")) }, "A released")
    }

    @Test func slotHoldingWaiterIsVisible() throws {
        #expect(try !store.slotHoldingWaiter(for: ["A"]))
        let plain = try store.registerWait(claim("A"))
        defer { plain.remove() }
        #expect(try !store.slotHoldingWaiter(for: ["A"]))
        var nested = claim("B", pid: 9)
        nested.holdsSlot = true
        let record = try store.registerWait(nested)
        #expect(try store.slotHoldingWaiter(for: ["A", "B"]))
        #expect(try !store.slotHoldingWaiter(for: ["A"]))
        record.remove()
        #expect(try !store.slotHoldingWaiter(for: ["B"]))
    }

    @Test func nextWaiterSweepsDeadWaitRecords() throws {
        let waits = root.url.appending(path: "devices/waits")
        try FileManager.default.createDirectory(at: waits, withIntermediateDirectories: true)
        let dead = waits.appending(path: "A.7.dead.json")
        try StoreCoding.encoder().encode(claim("A")).write(to: dead)
        let record = try store.registerWait(claim("A", pid: 8))
        defer { record.remove() }
        #expect(!FileManager.default.fileExists(atPath: dead.path))
        #expect(try store.snapshot().first?.waiting.map(\.pid) == [8])
    }

    @Test func unreadableHolderClaimIsUnknown() throws {
        let lockFile = root.url.appending(path: "devices/A.lock")
        try FileManager.default.createDirectory(at: lockFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: lockFile)
        let foreign = ForeignHolder(lockFile)
        defer { foreign.crash() }
        let status = try #require(try store.snapshot().first)
        #expect(status.udid == "A")
        #expect(status.holder?.label == "unknown")
        #expect(store.holder(udid: "A") == nil)
    }

    @Test func storeSnapshotLeavesDevicesOutAndDecodesWithoutThem() async throws {
        let result = try await store.acquire(udids: ["A"], claim: claim(), deadline: .now) { _ in }
        guard case .acquired(let lease) = result else { Issue.record("not acquired"); return }
        defer { lease.release() }
        #expect(try SlotStore(root: root.url).snapshot().devices.isEmpty, "the daemon's refresh never probes device locks")
        let old = try StoreCoding.decoder().decode(StoreSnapshot.self, from: Data(#"{"pools":[]}"#.utf8))
        #expect(old.devices.isEmpty)
    }
}
