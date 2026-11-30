import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// `disk.usage` (#804, ADR 0017): per-checkout sizes, cache, joined scans, progress, unknown projects.
@Suite(.timeLimit(.minutes(1))) struct DiskUsageTests {
    /// Counts scans and holds each one until `open` (when `holding`).
    final class ScanGate: Sendable {
        private struct State {
            var started = 0
            var holding: Bool
            var waiters: [CheckedContinuation<Void, Never>] = []
        }
        private let state: Mutex<State>
        init(holding: Bool) { state = Mutex(State(holding: holding)) }
        var started: Int { state.withLock { $0.started } }

        func pass() async {
            await withCheckedContinuation { continuation in
                let resume = state.withLock { state -> Bool in
                    state.started += 1
                    if state.holding { state.waiters.append(continuation) }
                    return !state.holding
                }
                if resume { continuation.resume() }
            }
        }

        func open() {
            let waiters = state.withLock { state in
                state.holding = false
                defer { state.waiters = [] }
                return state.waiters
            }
            for waiter in waiters { waiter.resume() }
        }
    }

    /// #868: the daemon database (with its WAL) and its backups, host-wide; backups nil while there are none. The
    /// database exists once the store holds a project (#1001).
    @Test func aScanReportsTheDatabaseAndItsBackups() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let paths = await r.manager.paths
        let none = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, refresh: true))
        #expect(none.databaseBackupBytes == nil)
        let files = [paths.databaseFile, URL(fileURLWithPath: paths.databaseFile.path + "-wal")]
        let onDisk = files.compactMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int }.reduce(0, +)
        #expect(onDisk > 0)
        #expect((none.databaseBytes ?? 0) > 0)

        try FileManager.default.createDirectory(at: paths.databaseBackupsRoot, withIntermediateDirectories: true)
        try Data(count: 40_000).write(to: paths.databaseBackupsRoot.appending(path: "daemon-2026-11-26.sqlite"))
        let usage = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, refresh: true))
        #expect((usage.databaseBytes ?? 0) > 0)
        #expect((usage.databaseBackupBytes ?? 0) >= 40_000)
    }

    @Test func aScanSizesEveryCheckoutAndItsArtifacts() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        try r.write(300_000, at: r.held + "/big.bin")
        try r.result("old", in: r.held, bytes: 60_000, daysAgo: 10)
        try r.result("new", in: r.held, bytes: 60_000, daysAgo: 1)
        try r.derivedData("App-held", for: r.held, bytes: 200_000)
        try r.derivedData("App-root", for: r.root, bytes: 20_000)
        try r.simulator("SIM-HELD", for: r.held, bytes: 100_000, cacheBytes: 10_000)
        r.setSimulators([DiskRig.Simulator(udid: "SIM-HELD", state: "Shutdown")])

        let usage = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id))

        #expect(usage.projectID == r.project.id)
        #expect(usage.scannedAt == ManagerFixture.now)
        #expect(!usage.volumes.isEmpty)
        #expect(Set(usage.checkouts.map(\.path)) == [r.root, r.held, r.free])
        let held = try #require(usage.checkouts.first { $0.path == r.held })
        #expect(held.slot == .held)
        #expect(held.sessionIDs == [r.heldSession.id])
        #expect(held.worktreeBytes >= 420_000)
        #expect(held.derivedDataBytes >= 200_000 && held.derivedDataBytes < 220_000)
        #expect(held.simulatorBytes >= 120_000)
        // Only `old` is past the rule's 7 days.
        #expect(held.disposableBytes >= 60_000 && held.disposableBytes < 120_000)
        let free = try #require(usage.checkouts.first { $0.path == r.free })
        #expect(free.slot == .free)
        #expect(free.sessionIDs.isEmpty)
        let root = try #require(usage.checkouts.first { $0.path == r.root })
        #expect(root.slot == nil)
        #expect(root.derivedDataBytes >= 20_000 && root.derivedDataBytes < 200_000)
        #expect(root.simulatorBytes == 0)
        // A slot under the root's folder would be counted once, in the slot: the root never holds the held slot's bytes.
        #expect(root.worktreeBytes < 300_000)
    }

    @Test func aSecondRequestReusesTheCacheUntilRefresh() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let gate = ScanGate(holding: false)
        await r.manager.setDiskScanHookForTesting { await gate.pass() }
        let first = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id))
        try r.write(500_000, at: r.held + "/later.bin")

        let cached = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id))
        #expect(cached == first)
        #expect(gate.started == 1)

        let fresh = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, refresh: true))
        #expect(gate.started == 2)
        let before = try #require(first.checkouts.first { $0.path == r.held }).worktreeBytes
        #expect(try #require(fresh.checkouts.first { $0.path == r.held }).worktreeBytes >= before + 500_000)
    }

    @Test func aRequestDuringAScanJoinsIt() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let gate = ScanGate(holding: true)
        await r.manager.setDiskScanHookForTesting { await gate.pass() }
        let manager = r.manager
        let id = r.project.id
        let first = Task { try await manager.diskUsage(DiskUsageParams(projectID: id)) }
        #expect(await waitFor { gate.started == 1 })
        // Joins even with `refresh`: the running scan is already fresh.
        let second = Task { try await manager.diskUsage(DiskUsageParams(projectID: id, refresh: true)) }
        #expect(await waitFor { await manager.diskUsageJoins == 1 })
        gate.open()
        let a = try #require(try await untilCancelled(first))
        let b = try #require(try await untilCancelled(second))
        #expect(a == b)
        #expect(gate.started == 1)
    }

    @Test func aScanThatStartedBeforeAReclaimIsAnsweredButNeverCached() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let gate = ScanGate(holding: true)
        await r.manager.setDiskScanHookForTesting { await gate.pass() }
        let manager = r.manager
        let id = r.project.id
        let stale = Task { try await manager.diskUsage(DiskUsageParams(projectID: id)) }
        #expect(await waitFor { gate.started == 1 })
        _ = try await manager.diskReclaim(DiskReclaimParams(projectID: id, dryRun: false, items: [DiskReclaimItem(kind: .freeSlot, path: r.free)]))
        gate.open()
        _ = try #require(try await untilCancelled(stale))

        let after = try await manager.diskUsage(DiskUsageParams(projectID: id))
        #expect(gate.started == 2, "the stale scan never filled the cache")
        #expect(!after.checkouts.contains { $0.path == r.free })
        await manager.waitForWorktreeCleanups(id)
    }

    @Test func eachMeasuredCheckoutIsReported() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        var events = r.f.hub.subscribe().makeAsyncIterator()
        _ = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id))
        var progress: [DiskUsageProgress] = []
        while progress.count < 3, let event = await events.next() {
            if case .diskUsageProgress(let update) = event.event { progress.append(update) }
        }
        #expect(progress == (1...3).map { DiskUsageProgress(projectID: r.project.id, done: $0, total: 3) })
    }

    @Test func anUnknownOrRemovedProjectIsNotFound() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let unknown = ProjectID(host: ManagerFixture.host, local: "nope")
        await #expect(throws: ProtocolError.self) { try await r.manager.diskUsage(DiskUsageParams(projectID: unknown)) }
        do {
            _ = try await r.manager.diskUsage(DiskUsageParams(projectID: unknown))
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
        _ = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id))
        _ = try await r.manager.removeProject(r.project.id, removeWorktrees: false, force: true)
        do {
            _ = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id))
            Issue.record("a removed project's cached usage was answered")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
    }

    @Test func theRequestIsRouted() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let response = await r.handler().handle(.diskUsage(DiskUsageParams(projectID: r.project.id)))
        guard case .diskUsage(let usage) = response else {
            Issue.record("unexpected \(response)")
            return
        }
        #expect(usage.checkouts.count == 3)
    }
}
