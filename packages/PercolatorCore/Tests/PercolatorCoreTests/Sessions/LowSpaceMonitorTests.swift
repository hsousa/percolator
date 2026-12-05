import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// A volume reader whose free space grows by `perGone` for every tracked path that no longer exists (a trashed slot, a
/// swept remnant). Paths containing `/kibble` are on volume `/other`, everything else on `/vol`; both start with 500 GB free.
final class FakeVolumes: VolumeSpaceReading {
    static let gb: Int64 = 1_000_000_000

    private struct State {
        var baseFree: [String: Int64] = ["/vol": 500 * FakeVolumes.gb, "/other": 500 * FakeVolumes.gb]
        var tracked: [String: [String]] = [:]
        var asked: [String] = []
        var unreadable: Set<String> = []
    }
    private let state = Mutex(State())
    let total: Int64 = 1000 * FakeVolumes.gb
    let perGone: Int64 = 10 * FakeVolumes.gb

    var asked: [String] { state.withLock { $0.asked } }

    func setFree(_ gb: Int64, on volume: String = "/vol") { state.withLock { $0.baseFree[volume] = gb * Self.gb } }
    func track(_ path: String, on volume: String = "/vol") { state.withLock { $0.tracked[volume, default: []].append(path) } }
    func setReadable(_ readable: Bool, _ volume: String) {
        state.withLock { if readable { $0.unreadable.remove(volume) } else { $0.unreadable.insert(volume) } }
    }

    static func volume(of path: String) -> String { path.contains("/kibble") ? "/other" : "/vol" }

    func space(of url: URL) -> VolumeSpace? {
        let volume = Self.volume(of: url.path)
        return state.withLock { state in
            state.asked.append(url.path)
            if state.unreadable.contains(volume) { return nil }
            let gone = state.tracked[volume, default: []].filter { !FileManager.default.fileExists(atPath: $0) }.count
            return VolumeSpace(mountPath: volume, total: total, free: (state.baseFree[volume] ?? 0) + Int64(gone) * perGone)
        }
    }
}

/// The low-space monitor (#803, ADR 0017): sweep, then trash free pool slots oldest-released first until above
/// `disk.lowSpace`; one `disk.lowSpace` event per episode.
@Suite(.timeLimit(.minutes(1))) struct LowSpaceMonitorTests {
    struct Rig {
        let f: ManagerFixture
        let snout: Project
        let kibble: Project
        let volumes: FakeVolumes
        var manager: SessionManager { f.manager }
    }

    /// Two pooled projects, `disk.lowSpace` = 100 GB (`lowSpace` nil: unset), every volume 1000 GB.
    func rig(lowSpace: String? = "100") async throws -> Rig {
        let f = try await ManagerFixture.make(worktreeReuse: true)
        // The fixture's config turns the monitor off (`"lowSpace": 0`).
        let config = try String(contentsOf: f.paths.configFile, encoding: .utf8)
        let replacement = lowSpace.map { #"{"lowSpace": \#($0)}"# } ?? "{}"
        try config.replacingOccurrences(of: #"{"lowSpace": 0}"#, with: replacement).write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let kibbleRepo = try await GitFixture.makeRepository(in: f.temp.url, name: "kibble")
        let snout = try await f.manager.addProject(path: f.repo.path)
        let kibble = try await f.manager.addProject(path: kibbleRepo.path)
        let volumes = FakeVolumes()
        await f.manager.setVolumeSpaceForTesting(volumes)
        return Rig(f: f, snout: snout, kibble: kibble, volumes: volumes)
    }

    /// Free slots, one per `(project, name, minutesAgo)`: every session is made before any is archived (a create would
    /// recycle a free slot), then each slot is released `minutesAgo` before the fixture's now and tracked by the fake volume.
    func freeSlots(_ r: Rig, _ specs: [(Project, String, Double)]) async throws -> [String] {
        var sessions: [(Session, Double)] = []
        for (project, name, minutesAgo) in specs {
            let session = try await r.manager.createSession(
                SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
            ).session
            sessions.append((session, minutesAgo))
        }
        var paths: [String] = []
        for (session, minutesAgo) in sessions {
            let path = try slotPath(session)
            _ = try await r.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
            await r.manager.waitForWorktreeCleanups(session.projectID)
            let releasedAt = ManagerFixture.now.addingTimeInterval(-minutesAgo * 60)
            await r.manager.setPoolSlots(r.manager.poolSlots(session.projectID).map {
                $0.path == path ? WorktreePoolSlot(path: path, releasedAt: releasedAt) : $0
            }, for: session.projectID)
            r.volumes.track(path, on: FakeVolumes.volume(of: path))
            paths.append(path)
        }
        // The archives' own checks (500 GB free: nothing to do) are done before the test lowers the space.
        await r.manager.waitForLowSpaceChecks()
        return paths
    }

    func slotPath(_ session: Session) throws -> String {
        guard case let .worktree(raw, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return URL(fileURLWithPath: raw, isDirectory: true).canonicalized.path
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// The `disk.lowSpace` events published since `events` was made, up to a marker published now.
    func reports(_ r: Rig, _ events: inout AsyncStream<SequencedEvent>.Iterator) async throws -> [DiskLowSpace] {
        let marker = "marker-\(UUID().uuidString)"
        try await r.f.store.updateProject(r.snout.id) { $0.name = marker }
        var found: [DiskLowSpace] = []
        while let event = await events.next() {
            if case .diskLowSpace(let report) = event.event { found.append(report) }
            if case .projectUpserted(let project) = event.event, project.name == marker { break }
        }
        return found
    }

    @Test func belowTheThresholdOldestFreeSlotsGoFirstAcrossProjectsUntilAbove() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slots = try await freeSlots(r, [(r.snout, "a", 30), (r.kibble, "b", 60), (r.snout, "c", 10)])
        let (snoutOld, kibbleOldest, snoutRecent) = (slots[0], slots[1], slots[2])
        r.volumes.setFree(85, on: "/vol")
        r.volumes.setFree(85, on: "/other")
        var events = r.f.hub.subscribe().makeAsyncIterator()

        await r.manager.checkLowSpace()

        // /other: kibble's slot alone gets it to 95 GB, still low with nothing left there.
        #expect(!exists(kibbleOldest))
        // /vol: the older snout slot gets it to 95, then the recent one to 105: both go.
        #expect(!exists(snoutOld))
        #expect(!exists(snoutRecent))
        let found = try await reports(r, &events).sorted { $0.volumePath < $1.volumePath }
        #expect(found == [
            DiskLowSpace(volumePath: "/other", freeBytes: 95 * FakeVolumes.gb, thresholdBytes: 100 * FakeVolumes.gb,
                         freedBytes: 10 * FakeVolumes.gb, trashedSlots: 1, stillLow: true),
            DiskLowSpace(volumePath: "/vol", freeBytes: 105 * FakeVolumes.gb, thresholdBytes: 100 * FakeVolumes.gb,
                         freedBytes: 20 * FakeVolumes.gb, trashedSlots: 2, stillLow: false),
        ])
    }

    /// A daemon without the monitor (#1149: test daemons) ignores the archive's check request: no volume read, nothing
    /// trashed or published, whatever the disk's free space.
    @Test func withTheMonitorOffAnArchivesCheckRequestDoesNothing() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slots = try await freeSlots(r, [(r.snout, "a", 30)])
        r.volumes.setFree(85, on: "/vol")
        await r.manager.setLowSpaceMonitorEnabled(false)
        let askedBefore = r.volumes.asked.count

        await r.manager.requestLowSpaceCheck()
        await r.manager.waitForLowSpaceChecks()

        #expect(exists(slots[0]))
        #expect(r.volumes.asked.count == askedBefore, "no volume read")
        #expect(await r.f.store.lowSpaceVolumes.isEmpty)
    }

    @Test func trashingStopsOnceAboveAndGoesOldestFirst() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slots = try await freeSlots(r, [(r.snout, "a", 30), (r.snout, "b", 60), (r.snout, "c", 10)])
        let (middle, oldest, newest) = (slots[0], slots[1], slots[2])
        r.volumes.setFree(85)

        await r.manager.checkLowSpace()

        #expect(!exists(oldest))
        #expect(!exists(middle))
        #expect(exists(newest), "above the threshold after two: the newest stays")
        #expect(await r.manager.poolSlots(r.snout.id).map(\.path) == [newest])
    }

    @Test func onlyTheLowVolumesSlotsGo() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slots = try await freeSlots(r, [(r.snout, "a", 60), (r.kibble, "b", 10)])
        let (snoutSlot, kibbleSlot) = (slots[0], slots[1])
        r.volumes.setFree(95, on: "/other")
        var events = r.f.hub.subscribe().makeAsyncIterator()

        await r.manager.checkLowSpace()

        #expect(exists(snoutSlot), "its volume has room, older or not")
        #expect(!exists(kibbleSlot))
        #expect(try await reports(r, &events).map(\.volumePath) == ["/other"])
    }

    @Test func theSweepsRunFirstAndASweepThatFreesEnoughTrashesNoSlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slot = try await freeSlots(r, [(r.snout, "a", 60)])[0]
        // A trash remnant no cleanup owns: the ownerless sweep deletes it, which frees 10 GB on the fake volume.
        let remnant = r.f.paths.worktreeTrashRoot.appending(path: "stale", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: remnant, withIntermediateDirectories: true)
        r.volumes.track(remnant.path)
        r.volumes.setFree(95)
        var events = r.f.hub.subscribe().makeAsyncIterator()

        await r.manager.checkLowSpace()

        #expect(!exists(remnant.path))
        #expect(exists(slot))
        #expect(try await reports(r, &events).isEmpty, "no slot trashed and not still low: nothing to report")
    }

    @Test func heldAndLockedSlotsStayAndStillLowIsReportedOncePerEpisode() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let locked = try await freeSlots(r, [(r.snout, "locked", 60)])[0]
        try await GitFixture.git(["worktree", "lock", locked], in: r.f.repo)
        let held = try await r.manager.createSession(
            SessionCreateParams(projectID: r.snout.id, name: "held", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        let heldPath = try slotPath(held)
        r.volumes.setFree(10)
        var events = r.f.hub.subscribe().makeAsyncIterator()

        await r.manager.checkLowSpace()
        #expect(exists(locked))
        #expect(exists(heldPath))
        #expect(await r.manager.poolSlots(r.snout.id).count == 2)
        let first = try await reports(r, &events)
        #expect(first == [DiskLowSpace(
            volumePath: "/vol", freeBytes: 10 * FakeVolumes.gb, thresholdBytes: 100 * FakeVolumes.gb, freedBytes: 0, trashedSlots: 0,
            stillLow: true
        )])

        // Still low ten minutes later: no repeat.
        await r.manager.checkLowSpace()
        #expect(try await reports(r, &events).isEmpty)

        // Above again ends the episode; low again is a new one.
        r.volumes.setFree(200)
        await r.manager.checkLowSpace()
        #expect(try await reports(r, &events).isEmpty)
        r.volumes.setFree(20)
        await r.manager.checkLowSpace()
        #expect(try await reports(r, &events).map(\.freeBytes) == [20 * FakeVolumes.gb])
    }

    @Test func zeroTurnsTheMonitorOff() async throws {
        let r = try await rig(lowSpace: "0")
        defer { r.f.temp.remove() }
        let slot = try await freeSlots(r, [(r.snout, "a", 60)])[0]
        r.volumes.setFree(1)
        r.volumes.setFree(1, on: "/other")

        await r.manager.checkLowSpace()

        #expect(exists(slot))
        #expect(r.volumes.asked.isEmpty, "off: no volume is even read")
    }

    @Test func unsetUsesTheDefaultThreshold() async throws {
        let r = try await rig(lowSpace: nil)
        defer { r.f.temp.remove() }
        let slot = try await freeSlots(r, [(r.snout, "a", 60)])[0]
        // Default for 1000 GB = 50 GB.
        r.volumes.setFree(55)
        await r.manager.checkLowSpace()
        #expect(exists(slot))
        r.volumes.setFree(45)
        await r.manager.checkLowSpace()
        #expect(!exists(slot))
    }

    @Test func theMonitorChecksEveryTenMinutesUntilCancelled() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slot = try await freeSlots(r, [(r.snout, "a", 60)])[0]
        let clock = ManualClock()
        let manager = r.manager
        r.volumes.setFree(10)
        let task = Task { await manager.runLowSpaceMonitor(clock: clock) }
        await clock.waitForSleepers(1)
        #expect(exists(slot), "no check at start: only every 10 min and after archives (ADR 0017)")
        #expect(await r.f.store.lowSpaceVolumes.map(\.volumePath) == ["/vol"], "the start's read-only probe lists it (#806)")

        clock.advance(by: SessionManager.lowSpaceCheckInterval)
        await clock.waitForSleepers(1)
        await r.manager.waitForLowSpaceChecks()
        #expect(!exists(slot))
        task.cancel()
        await task.value
        await r.manager.waitForWorktreeCleanups(r.snout.id)
    }

    @Test func anArchiveTriggersACheck() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        // Held first, so the next create gets a slot of its own instead of recycling this one's.
        let session = try await r.manager.createSession(
            SessionCreateParams(projectID: r.snout.id, name: "now", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        let old = try await freeSlots(r, [(r.snout, "old", 60)])[0]
        r.volumes.setFree(95)
        _ = try await r.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        await r.manager.waitForLowSpaceChecks()
        #expect(!exists(old), "the archive's check trashed the oldest free slot")
        #expect(exists(try slotPath(session)), "above after one: the just-released slot stays")
    }

    @Test func aShutdownStopsTheCheckBeforeAndBetweenItsSteps() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slot = try await freeSlots(r, [(r.snout, "a", 60)])[0]
        r.volumes.setFree(10)
        // The ownerless sweep is held at a remnant's deletion: the check waits on it when the shutdown begins.
        let gate = GatedTrashDeleter()
        await r.manager.setWorktreeTrashForTesting(WorktreeTrash(root: r.f.paths.worktreeTrashRoot, delete: { try await gate.delete($0) }))
        try FileManager.default.createDirectory(
            at: r.f.paths.worktreeTrashRoot.appending(path: "stale", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        let manager = r.manager
        let check = Task { await manager.checkLowSpace() }
        #expect(await waitFor { gate.asked.count == 1 })
        await manager.beginShutdown()
        gate.release()
        await untilCancelled(check)
        #expect(exists(slot), "nothing trashed once the daemon is stopping")
        // Already stopping: no check at all.
        let asked = r.volumes.asked.count
        await manager.checkLowSpace()
        #expect(r.volumes.asked.count == asked)
    }

    @Test func aVolumeThatCantBeReadEndsItsEpisode() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        r.volumes.setFree(10, on: "/other")
        var events = r.f.hub.subscribe().makeAsyncIterator()
        await r.manager.checkLowSpace()
        #expect(try await reports(r, &events).map(\.volumePath) == ["/other"])
        // Unmounted (or no longer watched) for a check, then back and still low: a new episode.
        r.volumes.setReadable(false, "/other")
        await r.manager.checkLowSpace()
        r.volumes.setReadable(true, "/other")
        await r.manager.checkLowSpace()
        #expect(try await reports(r, &events).map(\.volumePath) == ["/other"])
    }
}
