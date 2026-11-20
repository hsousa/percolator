import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The live low-space state (#806): each check leaves `StateStore.lowSpaceVolumes` = the watched volumes still below
/// `disk.lowSpace` after its reclaim, published as `disk.lowSpaceState` only when it changed.
extension LowSpaceMonitorTests {
    /// The `disk.lowSpaceState` events published since `events` was made, up to a marker published now.
    func states(_ r: Rig, _ events: inout AsyncStream<SequencedEvent>.Iterator) async throws -> [[DiskLowVolume]] {
        let marker = "marker-\(UUID().uuidString)"
        try await r.f.store.updateProject(r.snout.id) { $0.name = marker }
        var found: [[DiskLowVolume]] = []
        while let event = await events.next() {
            if case .diskLowSpaceState(let state) = event.event { found.append(state.volumes) }
            if case .projectUpserted(let project) = event.event, project.name == marker { break }
        }
        return found
    }

    func low(_ volume: String, free: Int64) -> DiskLowVolume {
        DiskLowVolume(volumePath: volume, freeBytes: free * FakeVolumes.gb, thresholdBytes: 100 * FakeVolumes.gb)
    }

    @Test func aStillLowVolumeIsListedUntilItIsAboveAgain() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        var events = r.f.hub.subscribe().makeAsyncIterator()
        r.volumes.setFree(10, on: "/other")
        r.volumes.setFree(20, on: "/vol")

        await r.manager.checkLowSpace()
        let both = [low("/other", free: 10), low("/vol", free: 20)]
        #expect(await r.f.store.lowSpaceVolumes == both, "sorted by mount point")
        #expect(await r.f.store.snapshot.lowSpaceVolumes == both)
        #expect(try await states(r, &events) == [both])

        // Unchanged at the next check: nothing sent.
        await r.manager.checkLowSpace()
        #expect(try await states(r, &events).isEmpty)

        // Free space moved: sent again with the new figure.
        r.volumes.setFree(30, on: "/vol")
        await r.manager.checkLowSpace()
        #expect(try await states(r, &events) == [[low("/other", free: 10), low("/vol", free: 30)]])

        // One above again: only the other stays; both above: none.
        r.volumes.setFree(200, on: "/vol")
        await r.manager.checkLowSpace()
        #expect(try await states(r, &events) == [[low("/other", free: 10)]])
        r.volumes.setFree(200, on: "/other")
        await r.manager.checkLowSpace()
        #expect(try await states(r, &events) == [[]])
        #expect(await r.f.store.lowSpaceVolumes.isEmpty)
    }

    @Test func aReclaimThatGetsAboveListsNothing() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        _ = try await freeSlots(r, [(r.snout, "a", 60)])
        var events = r.f.hub.subscribe().makeAsyncIterator()
        r.volumes.setFree(95)

        await r.manager.checkLowSpace()

        #expect(await r.f.store.lowSpaceVolumes.isEmpty, "the trashed slot freed enough")
        #expect(try await states(r, &events).isEmpty, "never listed, so nothing changed")
    }

    @Test func listedFreeSpaceIsWhatIsLeftAfterTheReclaim() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        _ = try await freeSlots(r, [(r.snout, "a", 60)])
        r.volumes.setFree(50)

        await r.manager.checkLowSpace()

        #expect(await r.f.store.lowSpaceVolumes == [low("/vol", free: 60)], "50 GB + the trashed slot's 10 GB")
    }

    @Test func turningTheMonitorOffOrAnUnreadableVolumeClearsTheList() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        r.volumes.setFree(10, on: "/other")
        await r.manager.checkLowSpace()
        #expect(await r.f.store.lowSpaceVolumes == [low("/other", free: 10)])

        r.volumes.setReadable(false, "/other")
        await r.manager.checkLowSpace()
        #expect(await r.f.store.lowSpaceVolumes.isEmpty, "an unmounted volume is no longer known to be low")

        r.volumes.setReadable(true, "/other")
        await r.manager.checkLowSpace()
        #expect(await r.f.store.lowSpaceVolumes == [low("/other", free: 10)])
        let config = try String(contentsOf: r.f.paths.configFile, encoding: .utf8)
        try config.replacingOccurrences(of: #"{"lowSpace": 100}"#, with: #"{"lowSpace": 0}"#)
            .write(to: r.f.paths.configFile, atomically: true, encoding: .utf8)
        await r.manager.checkLowSpace()
        #expect(await r.f.store.lowSpaceVolumes.isEmpty, "off: nothing is low")
    }

    @Test func theStartProbeListsLowVolumesWithoutReclaimingOrReporting() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slot = try await freeSlots(r, [(r.snout, "a", 60)])[0]
        var events = r.f.hub.subscribe().makeAsyncIterator()
        r.volumes.setFree(10)

        await r.manager.probeLowSpace()

        #expect(await r.f.store.lowSpaceVolumes == [low("/vol", free: 10)])
        #expect(exists(slot), "a probe trashes nothing")
        #expect(try await reports(r, &events).isEmpty, "nor reports: the first check does, once")
        await r.manager.checkLowSpace()
        #expect(try await reports(r, &events).map(\.volumePath) == ["/vol"])
    }

    @Test func theStartProbeListsNothingWhileTheMonitorIsOff() async throws {
        let r = try await rig(lowSpace: "0")
        defer { r.f.temp.remove() }
        r.volumes.setFree(1)
        await r.manager.probeLowSpace()
        #expect(await r.f.store.lowSpaceVolumes.isEmpty)
        #expect(r.volumes.asked.isEmpty)
    }

    /// Holds the ownerless sweep at a trash remnant's deletion, so the test acts between the check's read and its reclaim.
    func holdingTheSweeps(_ r: Rig) async throws -> GatedTrashDeleter {
        let gate = GatedTrashDeleter()
        await r.manager.setWorktreeTrashForTesting(WorktreeTrash(root: r.f.paths.worktreeTrashRoot, delete: { try await gate.delete($0) }))
        try FileManager.default.createDirectory(
            at: r.f.paths.worktreeTrashRoot.appending(path: "stale-\(UUID().uuidString)", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        return gate
    }

    @Test func aVolumeThatCantBeReadAgainAfterTheSweepsStaysListed() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        r.volumes.setFree(10)
        let gate = try await holdingTheSweeps(r)
        let manager = r.manager
        let check = Task { await manager.checkLowSpace() }
        #expect(await waitFor { gate.asked.count == 1 })
        r.volumes.setReadable(false, "/vol")
        gate.release()
        await untilCancelled(check)
        #expect(await r.f.store.lowSpaceVolumes == [low("/vol", free: 10)], "low at the check; unknown since is not fine")
    }

    @Test func aStoppingDaemonLeavesTheList() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        r.volumes.setFree(10)
        await r.manager.checkLowSpace()
        #expect(await r.f.store.lowSpaceVolumes == [low("/vol", free: 10)])
        let gate = try await holdingTheSweeps(r)
        let manager = r.manager
        let check = Task { await manager.checkLowSpace() }
        #expect(await waitFor { gate.asked.count == 1 })
        await manager.beginShutdown()
        r.volumes.setFree(200)
        gate.release()
        await untilCancelled(check)
        #expect(await r.f.store.lowSpaceVolumes == [low("/vol", free: 10)], "nothing published once stopping")
        await manager.probeLowSpace()
        #expect(await r.f.store.lowSpaceVolumes == [low("/vol", free: 10)], "nor by a probe")
    }
}
