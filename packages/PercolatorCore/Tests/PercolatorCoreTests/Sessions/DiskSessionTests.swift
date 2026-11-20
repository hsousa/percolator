import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Session-scoped `disk.usage` / `disk.reclaim` (#810, ADR 0018): an agent's own checkout only, the declared rules only.
@Suite(.timeLimit(.minutes(1))) struct DiskSessionTests {
    /// The held slot (the agent's session): `results/old` (disposable), `results/new` (kept by the rule), a DerivedData
    /// folder. The root: `results/old` (another checkout: never touched).
    struct Stage {
        let heldOld: String
        let heldNew: String
        let rootOld: String
    }

    func stage(_ r: DiskRig) throws -> Stage {
        try r.derivedData("App-held", for: r.held, bytes: 30_000)
        return Stage(
            heldOld: try r.result("old", in: r.held, bytes: 40_000, daysAgo: 10),
            heldNew: try r.result("new", in: r.held, bytes: 40_000, daysAgo: 1),
            rootOld: try r.result("old", in: r.root, bytes: 40_000, daysAgo: 10)
        )
    }

    func usage(_ r: DiskRig, _ session: SessionID? = nil) async throws -> DiskUsage {
        try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, sessionID: session ?? r.heldSession.id))
    }

    func prune(_ r: DiskRig, dryRun: Bool, session: SessionID? = nil, items: [DiskReclaimItem] = [DiskReclaimItem(kind: .automatic)])
        async throws -> DiskReclaimResult
    {
        try await r.manager.diskReclaim(DiskReclaimParams(
            projectID: r.project.id, dryRun: dryRun, items: items, sessionID: session ?? r.heldSession.id))
    }

    @Test func usageCoversOnlyTheSessionsCheckoutAndNamesItsMatches() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)

        let result = try await usage(r)

        #expect(result.checkouts.map(\.path) == [r.held])
        let checkout = try #require(result.checkouts.first)
        #expect(checkout.sessionIDs == [r.heldSession.id])
        #expect(checkout.disposablePaths == ["results/old"], "the rule keeps results/new")
        #expect(checkout.disposableBytes >= 40_000 && checkout.disposableBytes < 80_000)
        #expect(checkout.derivedDataBytes >= 30_000)
        #expect(checkout.worktreeBytes >= 80_000)
        #expect(result.volumes.count == 1)
        #expect(result.volumes.first?.lowSpaceBytes == nil, "the fixture turns the monitor off")
        #expect(await r.manager.diskUsageCache[r.project.id] == nil, "an agent's scan never fills the person's cache")
    }

    @Test func usageReportsTheLowSpaceThreshold() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let config = try String(contentsOf: r.f.paths.configFile, encoding: .utf8)
        try config.replacingOccurrences(of: #""lowSpace": 0"#, with: #""lowSpace": 5"#)
            .write(to: r.f.paths.configFile, atomically: true, encoding: .utf8)

        #expect(try await usage(r).volumes.first?.lowSpaceBytes == 5_000_000_000)
        let project = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, refresh: true))
        #expect(project.volumes.allSatisfy { $0.lowSpaceBytes == 5_000_000_000 }, "the person's answer carries it too")
    }

    @Test func aDryRunListsTheSessionsMatchesAndDeletesNothing() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)

        let result = try await prune(r, dryRun: true)

        #expect(result.entries.count == 1)
        let entry = try #require(result.entries.first)
        #expect(entry.item == DiskReclaimItem(kind: .automatic))
        #expect(entry.outcome == .candidate)
        #expect(entry.paths == ["results/old"])
        #expect(entry.bytes >= 40_000 && entry.bytes < 80_000)
        #expect(result.freedBytes == 0)
        for path in [s.heldOld, s.heldNew, s.rootOld] { #expect(r.exists(path), "\(path)") }
    }

    @Test func aPruneDeletesTheSessionsDeclaredMatchesOnly() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)

        let result = try await prune(r, dryRun: false)

        let entry = try #require(result.entries.first)
        #expect(entry.outcome == .removed)
        #expect(entry.paths == ["results/old"])
        #expect(result.freedBytes == entry.bytes && entry.bytes >= 40_000)
        #expect(!r.exists(s.heldOld))
        #expect(r.exists(s.heldNew), "retention applies, as in the daemon sweep")
        #expect(r.exists(s.rootOld), "another checkout is never touched")
        #expect(r.exists(r.derived.appending(path: "App-held").path), "DerivedData isn't a declared match")
    }

    @Test func aPruneWithNothingToDeleteIsSkipped() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let result = try await prune(r, dryRun: false)
        #expect(result.entries.map(\.outcome) == [.skipped])
        #expect(result.entries.first?.reason != nil)
        let dry = try await prune(r, dryRun: true)
        #expect(dry.entries.map(\.outcome) == [.skipped], "a dry run with nothing to delete says so")
    }

    @Test func aRunningBuildInTheCheckoutBlocksAPrune() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let held = r.held
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: held + "/App", running: true)] }

        let result = try await prune(r, dryRun: false)

        #expect(result.entries.map(\.outcome) == [.skipped])
        #expect(result.entries.first?.reason?.contains("running") == true)
        #expect(r.exists(s.heldOld))
        #expect(try await prune(r, dryRun: true).entries.map(\.outcome) == [.skipped])
    }

    @Test func aQueuedBuildInTheCheckoutDoesNotBlockAPrune() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let held = r.held, root = r.root
        // Queued here; running elsewhere (the root): neither is a build in this checkout.
        await r.manager.setTicketWorktrees {
            [TicketPlace(worktree: held, running: false), TicketPlace(worktree: root, running: true)]
        }

        let result = try await prune(r, dryRun: false)

        #expect(result.entries.map(\.outcome) == [.removed])
        #expect(!r.exists(s.heldOld))
        #expect(r.exists(s.rootOld))
    }

    @Test func anUnreadableSlotStoreBlocksAPrune() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        await r.manager.setTicketWorktrees { nil }
        let result = try await prune(r, dryRun: false)
        #expect(result.entries.map(\.outcome) == [.skipped])
        #expect(r.exists(s.heldOld))
    }

    @Test func aLiveRunningMarkerKeepsItsFolder() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        try "\(getpid())\n".write(toFile: s.heldOld + "/.running", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: ManagerFixture.now.addingTimeInterval(-10 * DiskRig.day)], ofItemAtPath: s.heldOld)

        let result = try await prune(r, dryRun: false)

        #expect(result.entries.map(\.outcome) == [.skipped])
        #expect(r.exists(s.heldOld))
    }

    @Test func onlyAutomaticItemsMayBeScopedToASession() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        for item in [
            DiskReclaimItem(kind: .freeSlot, path: r.free), DiskReclaimItem(kind: .slotBuildOutput, path: r.held),
            DiskReclaimItem(kind: .simulatorCaches, udid: "SIM"),
        ] {
            await expectCode(.invalidRequest) { _ = try await prune(r, dryRun: false, items: [DiskReclaimItem(kind: .automatic), item]) }
            await expectCode(.invalidRequest) { _ = try await prune(r, dryRun: true, items: [item]) }
        }
        await expectCode(.invalidRequest) { _ = try await prune(r, dryRun: false, items: []) }
        #expect(r.exists(r.free))
    }

    @Test func aSessionOutsideTheProjectOrGoneIsNotFound() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let stranger = SessionID(host: ManagerFixture.host, local: "nobody")
        await expectCode(.notFound) { _ = try await usage(r, stranger) }
        await expectCode(.notFound) { _ = try await prune(r, dryRun: true, session: stranger) }
        let otherRepo = try await GitFixture.makeRepository(in: r.f.temp.url, name: "other")
        let other = try await r.f.manager.addProject(path: otherRepo.path)
        let otherHome = try #require(await r.f.store.project(other.id)?.homeSessionID)
        await expectCode(.notFound) { _ = try await usage(r, otherHome) }
        await expectCode(.notFound) { _ = try await prune(r, dryRun: false, session: otherHome) }
    }

    @Test func anArchivedSessionIsRefused() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        _ = try await r.manager.archiveSession(SessionArchiveParams(sessionID: r.heldSession.id, removeWorktree: false, force: true))
        await expectCode(.invalidRequest) { _ = try await usage(r) }
        await expectCode(.invalidRequest) { _ = try await prune(r, dryRun: false) }
        #expect(r.exists(s.rootOld))
    }

    @Test func aMissingCheckoutIsWorktreeMissing() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        try FileManager.default.removeItem(atPath: r.held)
        await expectCode(.worktreeMissing) { _ = try await usage(r) }
        await expectCode(.worktreeMissing) { _ = try await prune(r, dryRun: false) }
    }

    /// A prune waits in the sweep queue; the session archived meanwhile is re-checked at its turn and nothing goes.
    @Test func aSessionArchivedWhileItsPruneWaitsIsRefusedAtItsTurn() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        let gate = DiskReclaimTests.TicketGate()
        await r.manager.setTicketWorktrees { await gate.pass(); return [] }
        let manager = r.manager
        let params = DiskReclaimParams(
            projectID: r.project.id, dryRun: false, items: [DiskReclaimItem(kind: .automatic)], sessionID: r.heldSession.id)
        await manager.scheduleDisposableSweep(r.project.id)
        #expect(await waitFor { await gate.passes == 1 }, "the daemon sweep holds the queue")
        let run = Task { try await manager.diskReclaim(params) }
        #expect(await staysFalse(for: .milliseconds(200)) { await gate.passes > 1 })
        _ = try await manager.archiveSession(SessionArchiveParams(sessionID: r.heldSession.id, removeWorktree: false, force: true))
        await gate.open()
        var refused = false
        do {
            _ = try await untilCancelled(run)
        } catch let error as ProtocolError {
            refused = error.code == .invalidRequest
        }
        // The archive's own slot release decides what happens to the folder's files; the prune never ran.
        #expect(refused, "the prune of an archived session went on")
    }

    @Test func usageWithUnknownUseHasNoPathListAndAnswersOnlyTheCallersID() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        let home = try #require(await r.f.store.project(r.project.id)?.homeSessionID)
        let second = try await r.manager.createSession(SessionCreateParams(projectID: r.project.id, name: "second", workspace: .root)).session
        await r.manager.setTicketWorktrees { nil }

        let usage = try await usage(r, second.id)

        #expect(usage.checkouts.map(\.path) == [r.root])
        #expect(usage.checkouts.first?.sessionIDs == [second.id], "never the home session's id: \(home)")
        #expect(usage.checkouts.first?.disposablePaths == nil, "unknown, never an empty list")
    }

    @Test func anotherBusySessionInTheCheckoutBlocksAPruneButTheCallersOwnTurnDoesNot() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let home = try #require(await r.f.store.project(r.project.id)?.homeSessionID)
        let second = try await r.manager.createSession(SessionCreateParams(projectID: r.project.id, name: "second", workspace: .root)).session
        _ = try await r.f.store.updateSession(second.id) { $0.status = .running }
        _ = try await r.f.store.updateSession(home) { $0.status = .running }

        let blocked = try await prune(r, dryRun: false, session: second.id)

        #expect(blocked.entries.map(\.outcome) == [.skipped])
        #expect(blocked.entries.first?.reason?.contains("Another session") == true)
        #expect(r.exists(s.rootOld))
        _ = try await r.f.store.updateSession(home) { $0.status = .idle }
        let pruned = try await prune(r, dryRun: false, session: second.id)
        #expect(pruned.entries.map(\.outcome) == [.removed], "the caller's own running turn never blocks it")
        #expect(!r.exists(s.rootOld))
    }

    /// Planning awaits git: a queued build admitted meanwhile is caught by the read right before deleting.
    @Test func aBuildStartedWhileThePruneWasPlanningBlocksIt() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let held = r.held
        let reads = SlotCounter()
        await r.manager.setTicketWorktrees {
            reads.increment()
            return [TicketPlace(worktree: held, running: reads.value > 1)]
        }

        let result = try await prune(r, dryRun: false)

        #expect(reads.value == 2)
        #expect(result.entries.map(\.outcome) == [.skipped])
        #expect(result.entries.first?.reason?.contains("running") == true)
        #expect(r.exists(s.heldOld))
        await r.manager.setTicketWorktrees { nil }
        #expect(try await prune(r, dryRun: false).entries.map(\.outcome) == [.skipped], "unreadable on either read: nothing goes")
    }

    @Test func onlyAPruneThatDeletedDropsThePersonsCachedScan() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        _ = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id))
        let held = r.held
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: held, running: true)] }
        _ = try await prune(r, dryRun: false)
        #expect(await r.manager.diskUsageCache[r.project.id] != nil, "a skipped prune changed nothing")
        await r.manager.setTicketWorktrees(nil)
        _ = try await prune(r, dryRun: false)
        #expect(await r.manager.diskUsageCache[r.project.id] == nil)
    }

    @Test func aRootSessionPrunesTheRootOnly() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let home = try #require(await r.f.store.project(r.project.id)?.homeSessionID)

        let usage = try await usage(r, home)
        #expect(usage.checkouts.map(\.path) == [r.root])
        #expect(usage.checkouts.first?.disposablePaths == ["results/old"])
        let result = try await prune(r, dryRun: false, session: home)

        #expect(result.entries.map(\.outcome) == [.removed])
        #expect(!r.exists(s.rootOld))
        #expect(r.exists(s.heldOld), "a slot inside or beside the root is another checkout")
    }

    @Test func thePathListIsBounded() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        for index in 0..<(DiskReclaimEntry.maxPaths + 5) { try r.result("r\(index)", in: r.held, bytes: 10, daysAgo: 10) }

        #expect(try await usage(r).checkouts.first?.disposablePaths?.count == DiskReclaimEntry.maxPaths)
        let result = try await prune(r, dryRun: false)
        #expect(result.entries.first?.paths?.count == DiskReclaimEntry.maxPaths)
        #expect(!FileManager.default.fileExists(atPath: r.held + "/results/r\(DiskReclaimEntry.maxPaths + 4)"), "all go, only the list is cut")
    }
}
