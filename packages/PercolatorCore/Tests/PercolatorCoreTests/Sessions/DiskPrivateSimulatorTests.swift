import Foundation
import PercolatorProtocol
import Slots
import Testing
@testable import PercolatorCore

/// Expired private simulators (#1019) in `disk.usage`/`disk.reclaim` and the daemon's automatic sweep.
@Suite(.timeLimit(.minutes(1))) struct DiskPrivateSimulatorTests {
    struct Stage {
        /// Expired / fresh in the held slot (the agent's session), expired in the root.
        let old: String
        let fresh: String
        let rootOld: String
    }

    func stage(_ r: DiskRig) throws -> Stage {
        let stage = Stage(
            old: try r.privateSimulator("OLD", for: r.held, daysAgo: 15),
            fresh: try r.privateSimulator("FRESH", for: r.held, daysAgo: 13),
            rootOld: try r.privateSimulator("ROOT-OLD", for: r.root, daysAgo: 20)
        )
        r.setSimulators(["OLD", "FRESH", "ROOT-OLD"].map { DiskRig.Simulator(udid: $0, state: "Shutdown") })
        return stage
    }

    private func dropRules(_ r: DiskRig) throws {
        try GitFixture.write("{}", to: ".percolator.json", in: r.f.repo)
    }

    private func usage(_ r: DiskRig, session: Bool = true) async throws -> DiskUsage {
        try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, sessionID: session ? r.heldSession.id : nil))
    }

    private func reclaim(_ r: DiskRig, dryRun: Bool, session: Bool) async throws -> DiskReclaimResult {
        try await r.manager.diskReclaim(DiskReclaimParams(
            projectID: r.project.id, dryRun: dryRun, items: [DiskReclaimItem(kind: .automatic)],
            sessionID: session ? r.heldSession.id : nil))
    }

    private func registered(_ r: DiskRig) throws -> [String] { try r.registry.entries().map(\.udid).sorted() }

    @Test func aSessionsUsageListsItsExpiredSimulatorsAsDisposable() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        try r.result("old", in: r.held, bytes: 40_000, daysAgo: 10)

        let checkout = try #require(try await usage(r).checkouts.first)

        #expect(checkout.disposablePaths == ["results/old", s.old])
        #expect(checkout.disposableBytes >= 100_000 && checkout.disposableBytes < 160_000, "results/old + the expired one")
        #expect(r.deletedSimulators.isEmpty)
    }

    @Test func aProjectsUsageCountsExpiredSimulatorsInEachCheckout() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)

        let result = try await usage(r, session: false)

        let bytes = Dictionary(uniqueKeysWithValues: result.checkouts.map { ($0.path, $0.disposableBytes) })
        for path in [r.held, r.root] { #expect((bytes[path] ?? 0) >= 60_000 && (bytes[path] ?? 0) < 120_000, "\(path)") }
        #expect(bytes[r.free] == 0)
        #expect(r.deletedSimulators.isEmpty)
    }

    @Test func withoutDeclaredRulesExpiredSimulatorsAreStillDisposable() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        try dropRules(r)

        #expect(try await usage(r).checkouts.first?.disposablePaths == [s.old])
        let dry = try await reclaim(r, dryRun: true, session: true)
        #expect(dry.entries.first?.paths == [s.old])
        #expect(r.deletedSimulators.isEmpty)
        let run = try await reclaim(r, dryRun: false, session: true)
        #expect(run.entries.map(\.outcome) == [.removed])
        #expect(r.deletedSimulators == ["OLD"])
    }

    @Test func aSessionsDryRunDeletesNothingAndItsPruneTakesItsOwnOnly() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)

        let dry = try await reclaim(r, dryRun: true, session: true)
        #expect(dry.entries.map(\.outcome) == [.candidate])
        #expect(dry.entries.first?.paths == [s.old])
        #expect((dry.entries.first?.bytes ?? 0) >= 60_000)
        #expect(r.deletedSimulators.isEmpty)
        #expect(try registered(r) == ["FRESH", "OLD", "ROOT-OLD"])

        let run = try await reclaim(r, dryRun: false, session: true)
        #expect(run.entries.map(\.outcome) == [.removed])
        #expect(run.entries.first?.paths == [s.old])
        #expect(run.freedBytes >= 60_000)
        #expect(r.deletedSimulators == ["OLD"])
        #expect(try registered(r) == ["FRESH", "ROOT-OLD"])
    }

    @Test func aPruneThatCannotDeleteTheSimulatorIsSkipped() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        r.runner.replies["OLD"] = CommandResult(status: 1, stdout: "", stderr: "busy")

        let run = try await reclaim(r, dryRun: false, session: true)

        #expect(run.entries.map(\.outcome) == [.skipped])
        #expect(run.freedBytes == 0)
        #expect(try registered(r).contains("OLD"))
    }

    /// The daemon's sweep takes expired simulators whatever builds run: one the rig itself left queued would delete them
    /// under any test here (#1034).
    @Test func theRigLeavesNoSweepOfItsOwnToTakeSimulatorsStagedLater() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)

        await r.manager.waitForOwnerlessSweeps()

        #expect(r.deletedSimulators.isEmpty)
    }

    @Test func aRunningBuildKeepsTheSessionsExpiredSimulator() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        let held = r.held
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: held, running: true)] }

        let run = try await reclaim(r, dryRun: false, session: true)

        #expect(run.entries.map(\.outcome) == [.skipped])
        #expect(r.deletedSimulators.isEmpty)
    }

    @Test(arguments: [true, false]) func theProjectsAutomaticItemTakesEveryCheckoutsExpiredSimulators(rules: Bool) async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        if !rules { try dropRules(r) }

        let dry = try await r.manager.diskReclaim(DiskReclaimParams(projectID: r.project.id, dryRun: true))
        let candidate = try #require(dry.entries.first { $0.item.kind == .automatic })
        #expect(candidate.bytes >= 120_000)
        #expect(r.deletedSimulators.isEmpty)

        let run = try await reclaim(r, dryRun: false, session: false)

        #expect(run.entries.map(\.outcome) == [.removed])
        #expect(run.freedBytes >= 120_000)
        #expect(r.deletedSimulators.sorted() == ["OLD", "ROOT-OLD"])
        #expect(try registered(r) == ["FRESH"])
    }

    @Test func aNonGitProjectListsNoneAsDisposableButTheSweepStillTakesThem() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let folder = r.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await r.manager.addProject(path: folder.path)
        let session = try await r.manager.createSession(SessionCreateParams(projectID: project.id, name: "plain", workspace: .root)).session
        try r.privateSimulator("PLAIN", for: folder.canonicalized.path, daysAgo: 15)
        r.setSimulators([DiskRig.Simulator(udid: "PLAIN", state: "Shutdown")])

        let mine = try await r.manager.diskUsage(DiskUsageParams(projectID: project.id, sessionID: session.id))
        let all = try await r.manager.diskUsage(DiskUsageParams(projectID: project.id))

        #expect(mine.checkouts.first?.disposablePaths == nil)
        #expect((mine.checkouts + all.checkouts).allSatisfy { $0.disposableBytes == 0 })
        await r.manager.sweepOwnerless()
        #expect(r.deletedSimulators == ["PLAIN"])
    }

    @Test func anExpiredSimulatorsCachesAreNotASecondItem() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        for udid in ["OLD", "FRESH"] { try r.write(20_000, at: r.cacheDirectory(udid, "coresymbolicationd") + "/blob") }

        let dry = try await r.manager.diskReclaim(DiskReclaimParams(projectID: r.project.id, dryRun: true))

        #expect(dry.entries.filter { $0.item.kind == .simulatorCaches }.map(\.item.udid) == ["FRESH"])
    }

    @Test func unknownUseLeavesTheSessionsListUnknown() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        try dropRules(r)
        await r.manager.setTicketWorktrees { nil }

        #expect(try await usage(r).checkouts.first?.disposablePaths == nil)
    }

    /// The daemon's sweep takes them wherever their checkout is, a project of Percolator's or not.
    @Test func theDaemonsSweepDeletesExpiredSimulatorsOfEveryCheckout() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        try r.privateSimulator("ELSEWHERE", for: r.f.temp.url.path, daysAgo: 15)

        await r.manager.sweepOwnerless()

        #expect(r.deletedSimulators.sorted() == ["ELSEWHERE", "OLD", "ROOT-OLD"])
        #expect(try registered(r) == ["FRESH"])
    }
}
