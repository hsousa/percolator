import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `disk.reclaim` (#804, ADR 0017): dry-run candidates, deletion of chosen items, and items in use when their turn comes.
@Suite(.timeLimit(.minutes(1))) struct DiskReclaimTests {
    /// Root: `results/old` (disposable) + `results/new` (kept by the rule). Held slot: `results/new` (kept by the rule,
    /// build output of an idle slot), a DerivedData folder. Simulators: one shut down (caches), one booted.
    struct Stage {
        let rootOld: String
        let rootNew: String
        let heldNew: String
        let heldDerived: String
        let freeFile: String
    }

    func stage(_ r: DiskRig) throws -> Stage {
        let stage = Stage(
            rootOld: try r.result("old", in: r.root, bytes: 40_000, daysAgo: 10),
            rootNew: try r.result("new", in: r.root, bytes: 40_000, daysAgo: 1),
            heldNew: try r.result("new", in: r.held, bytes: 70_000, daysAgo: 1),
            heldDerived: try r.derivedData("App-held", for: r.held, bytes: 90_000),
            freeFile: try r.write(30_000, at: r.free + "/results/warm.bin")
        )
        try r.simulator("SIM-OFF", for: r.held, bytes: 50_000, cacheBytes: 20_000)
        try r.simulator("SIM-ON", for: r.root, bytes: 50_000, cacheBytes: 20_000)
        r.setSimulators([DiskRig.Simulator(udid: "SIM-OFF", state: "Shutdown"), DiskRig.Simulator(udid: "SIM-ON", state: "Booted")])
        return stage
    }

    func items(_ r: DiskRig) -> Set<DiskReclaimItem> {
        [
            DiskReclaimItem(kind: .automatic),
            DiskReclaimItem(kind: .freeSlot, path: r.free),
            DiskReclaimItem(kind: .slotBuildOutput, path: r.held),
            DiskReclaimItem(kind: .simulatorCaches, udid: "SIM-OFF"),
        ]
    }

    func reclaim(_ r: DiskRig, dryRun: Bool, items: [DiskReclaimItem]? = nil) async throws -> DiskReclaimResult {
        try await r.manager.diskReclaim(DiskReclaimParams(projectID: r.project.id, dryRun: dryRun, items: items))
    }

    @Test func aDryRunListsEveryCandidateWithItsSizeAndDeletesNothing() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)

        let result = try await reclaim(r, dryRun: true)

        #expect(result.dryRun)
        #expect(result.freedBytes == 0)
        #expect(Set(result.entries.map(\.item)) == items(r))
        #expect(result.entries.allSatisfy { $0.outcome == .candidate })
        func bytes(_ kind: DiskReclaimKind) -> Int64 { result.entries.first { $0.item.kind == kind }?.bytes ?? -1 }
        #expect(bytes(.automatic) >= 40_000 && bytes(.automatic) < 80_000, "root old only: new is kept by the rule")
        #expect(bytes(.freeSlot) >= 30_000)
        #expect(bytes(.slotBuildOutput) >= 160_000, "the held slot's results/new (retention ignored) + its DerivedData")
        #expect(bytes(.simulatorCaches) >= 40_000 && bytes(.simulatorCaches) < 90_000, "both caches, not the device")
        for path in [s.rootOld, s.rootNew, s.heldNew, s.heldDerived, s.freeFile, r.cacheDirectory("SIM-OFF", "coresymbolicationd")] {
            #expect(r.exists(path), "\(path)")
        }
    }

    @Test func aDryRunOfNamedItemsListsOnlyThose() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        let result = try await reclaim(r, dryRun: true, items: [DiskReclaimItem(kind: .freeSlot, path: r.free)])
        #expect(result.entries.map(\.item) == [DiskReclaimItem(kind: .freeSlot, path: r.free)])
        #expect(result.entries.first?.outcome == .candidate)
    }

    @Test func aRunDeletesTheChosenItems() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let dry = try await reclaim(r, dryRun: true)

        let result = try await reclaim(r, dryRun: false, items: dry.entries.map(\.item))
        await r.manager.waitForWorktreeCleanups(r.project.id)

        #expect(!result.dryRun)
        #expect(result.entries.allSatisfy { $0.outcome == .removed }, "\(result.entries)")
        #expect(result.freedBytes == result.entries.map(\.bytes).reduce(0, +))
        #expect(result.freedBytes >= 40_000 + 30_000 + 160_000 + 40_000)
        #expect(!r.exists(s.rootOld))
        #expect(r.exists(s.rootNew), "automatic keeps what the rule keeps")
        #expect(!r.exists(s.heldNew), "an idle held slot's declared matches go whatever their age")
        #expect(!r.exists(s.heldDerived))
        #expect(r.exists(r.held), "the held slot itself stays")
        #expect(!r.exists(r.free))
        #expect(await r.manager.poolSlots(r.project.id).map(\.path) == [r.held])
        #expect(!r.exists(r.cacheDirectory("SIM-OFF", "coresymbolicationd")))
        #expect(!r.exists(r.cacheDirectory("SIM-OFF", "PRBPosterExtensionDataStore")))
        #expect(r.exists(r.devices.appending(path: "SIM-OFF/data/Library/Preferences/blob").path), "the simulator itself stays")
        #expect(r.exists(r.cacheDirectory("SIM-ON", "coresymbolicationd")))
        #expect(r.exists(r.root + "/.percolator.json"))
    }

    @Test func itemsTakenIntoUseSinceTheDryRunAreSkipped() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let dry = try await reclaim(r, dryRun: true)
        // Meanwhile: a create recycles the free slot, a build queues in the held slot, the simulator boots.
        let taker = try await DiskRig.create(r.f, r.project, "taker")
        #expect(try DiskRig.slotPath(taker) == r.free)
        let held = r.held
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: held + "/sub", running: false)] }
        r.setSimulators([DiskRig.Simulator(udid: "SIM-OFF", state: "Booted"), DiskRig.Simulator(udid: "SIM-ON", state: "Booted")])

        let result = try await reclaim(r, dryRun: false, items: dry.entries.map(\.item).filter { $0.kind != .automatic })

        #expect(result.entries.count == 3)
        #expect(result.entries.allSatisfy { $0.outcome == .skipped && $0.bytes == 0 && $0.reason != nil }, "\(result.entries)")
        #expect(result.freedBytes == 0)
        for path in [s.heldNew, s.heldDerived, s.freeFile, r.cacheDirectory("SIM-OFF", "coresymbolicationd")] {
            #expect(r.exists(path), "\(path)")
        }
    }

    @Test func aTicketInACheckoutKeepsItOutOfAutomatic() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let root = r.root
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: root, running: false)] }
        let dry = try await reclaim(r, dryRun: true)
        #expect(!dry.entries.contains { $0.item.kind == .automatic })
        let result = try await reclaim(r, dryRun: false, items: [DiskReclaimItem(kind: .automatic)])
        #expect(result.entries.map(\.outcome) == [.skipped])
        #expect(r.exists(s.rootOld))
    }

    @Test func aLiveRunningMarkerKeepsItsFolder() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        try "\(getpid())\n".write(toFile: s.heldNew + "/.running", atomically: true, encoding: .utf8)
        let result = try await reclaim(r, dryRun: false, items: [DiskReclaimItem(kind: .slotBuildOutput, path: r.held)])
        #expect(r.exists(s.heldNew))
        #expect(!r.exists(s.heldDerived))
        let entry = try #require(result.entries.first)
        #expect(entry.outcome == .removed)
        #expect(entry.bytes >= 90_000 && entry.bytes < 160_000, "only the DerivedData counts")
    }

    @Test func aBusySessionKeepsItsSlotsBuildOutput() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        try await r.f.store.updateSession(r.heldSession.id) { $0.status = .running }

        let dry = try await reclaim(r, dryRun: true)
        #expect(!dry.entries.contains { $0.item.kind == .slotBuildOutput })
        let result = try await reclaim(r, dryRun: false, items: [DiskReclaimItem(kind: .slotBuildOutput, path: r.held)])
        #expect(result.entries.map(\.outcome) == [.skipped])
        #expect(r.exists(s.heldNew) && r.exists(s.heldDerived))
    }

    /// Counts passes through the xcslot ticket read (every disposable context reads it) and holds them until `open`.
    actor TicketGate {
        private(set) var passes = 0
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func pass() async {
            passes += 1
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            opened = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }

    @Test func anAutomaticReclaimIsQueuedWithTheDaemonSweeps() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let gate = TicketGate()
        await r.manager.setTicketWorktrees { await gate.pass(); return [] }
        let manager = r.manager
        let id = r.project.id
        let run = Task { try await manager.diskReclaim(DiskReclaimParams(projectID: id, dryRun: false, items: [DiskReclaimItem(kind: .automatic)])) }
        #expect(await waitFor { await gate.passes == 1 })
        // A sweep scheduled meanwhile waits for the reclaim instead of deleting the same matches beside it.
        await manager.scheduleDisposableSweep(id)
        #expect(await staysFalse(for: .milliseconds(300)) { await gate.passes > 1 })
        await gate.open()
        let result = try #require(try await untilCancelled(run))
        await manager.waitForDisposableSweeps(id)
        #expect(await gate.passes == 2)
        #expect(result.entries.map(\.outcome) == [.removed])
        #expect(!r.exists(s.rootOld))
    }

    @Test func aRemovalDuringAReclaimStopsItBeforeDeleting() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        let gate = TicketGate()
        await r.manager.setTicketWorktrees { await gate.pass(); return [] }
        let manager = r.manager
        let id = r.project.id
        let run = Task { try await manager.diskReclaim(DiskReclaimParams(projectID: id, dryRun: false, items: [DiskReclaimItem(kind: .automatic)])) }
        #expect(await waitFor { await gate.passes == 1 })
        await manager.markRemovingForTesting(id)
        await gate.open()
        do {
            _ = try await untilCancelled(run)
            Issue.record("the reclaim of a project being removed went on")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
        #expect(r.exists(s.rootOld))
    }

    @Test func anUnreadableXcslotStoreOrGitFailureDeletesNothing() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let s = try stage(r)
        await r.manager.setTicketWorktrees { nil }
        let dry = try await reclaim(r, dryRun: true)
        #expect(!dry.entries.contains { $0.item.kind == .automatic || $0.item.kind == .slotBuildOutput })
        let unreadable = try await reclaim(r, dryRun: false, items: [
            DiskReclaimItem(kind: .automatic), DiskReclaimItem(kind: .slotBuildOutput, path: r.held),
        ])
        #expect(unreadable.entries.allSatisfy { $0.outcome == .skipped && $0.reason?.contains("unreadable") == true }, "\(unreadable.entries)")

        await r.manager.setTicketWorktrees(nil)
        // `git worktree list` fails in a repository git can't read.
        let git = r.f.repo.appending(path: ".git").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: git)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git) }
        let failed = try await reclaim(r, dryRun: false, items: [DiskReclaimItem(kind: .automatic)])
        #expect(failed.entries.map(\.outcome) == [.skipped])
        #expect(r.exists(s.rootOld) && r.exists(s.heldNew) && r.exists(s.heldDerived))
    }

    @Test func itemsThatArentThisProjectsAreSkipped() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        let result = try await reclaim(r, dryRun: false, items: [
            DiskReclaimItem(kind: .freeSlot, path: r.held),
            DiskReclaimItem(kind: .freeSlot, path: "/nowhere"),
            DiskReclaimItem(kind: .slotBuildOutput, path: r.root),
            DiskReclaimItem(kind: .slotBuildOutput, path: r.free),
            DiskReclaimItem(kind: .simulatorCaches, udid: "SIM-ON"),
            DiskReclaimItem(kind: .simulatorCaches, udid: "OTHER"),
            DiskReclaimItem(kind: .freeSlot),
        ])
        #expect(result.entries.count == 7)
        #expect(result.entries.allSatisfy { $0.outcome == .skipped }, "\(result.entries)")
        #expect(r.exists(r.held))
        #expect(r.exists(r.free))
    }

    @Test func refusals() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        func code(_ params: DiskReclaimParams) async -> ProtocolError.Code? {
            do {
                _ = try await r.manager.diskReclaim(params)
                return nil
            } catch let error as ProtocolError {
                return error.code
            } catch {
                return .internalError
            }
        }
        #expect(await code(DiskReclaimParams(projectID: r.project.id, dryRun: false)) == .invalidRequest, "a run names its items")
        #expect(await code(DiskReclaimParams(projectID: ProjectID(host: ManagerFixture.host, local: "nope"), dryRun: true)) == .notFound)
        let plain = r.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let notGit = try await r.manager.addProject(path: plain.path)
        #expect(await code(DiskReclaimParams(projectID: notGit.id, dryRun: true)) == .invalidRequest)
    }

    @Test func theRequestIsRouted() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        _ = try stage(r)
        let response = await r.handler().handle(.diskReclaim(DiskReclaimParams(projectID: r.project.id, dryRun: true)))
        guard case .diskReclaim(let result) = response else {
            Issue.record("unexpected \(response)")
            return
        }
        #expect(result.entries.count == 4)
    }
}
