import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorHoldTests {
    private let params = SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: "A1")
    private let a = UUID(), b = UUID()

    /// A fresh `StubWorker` per factory call, remembered.
    final class WorkerBox: Sendable {
        private let made = Mutex<[StubWorker]>([])
        func next() -> StubWorker { made.withLock { let worker = StubWorker(); $0.append(worker); return worker } }
        var all: [StubWorker] { made.withLock { $0 } }
    }

    /// Zero warm grace: these tests pin the release semantics with an immediate stop (warm: `SimulatorWarmGraceTests`).
    private func make(_ workers: WorkerBox) -> SimulatorService {
        SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in workers.next() }, attachments: RecordingAttacher(),
                         validator: SimulatorProvider.validateLoose, warmGrace: .zero)
    }

    @Test func twoClientsOnOneDeviceShareOneWorkerAndTheFirstLeavingKeepsIt() async throws {
        let workers = WorkerBox()
        let service = make(workers)
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(params, holder: b, wantsRing: false)
        try #require(workers.all.count == 1)
        #expect(await service.holders(udid: "A1") == [a, b])
        try await service.release(params, holder: a)
        #expect(await service.isAttached("A1"))
        #expect(await workers.all[0].stopped == false)
        try await service.release(params, holder: b)
        #expect(await service.isAttached("A1") == false)
        #expect(await workers.all[0].stopped)
    }

    /// The booted inventory's reasons (#1304): a ring-less attach marks its connection as an agent's tool until it ends.
    @Test func holdKindsTellClientsToolsAndTheRestApart() async throws {
        let service = make(WorkerBox())
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(params, holder: b, wantsRing: false, startsRing: false)
        _ = try await service.attach(params, wantsRing: false)
        #expect(await service.holdKinds() == ["A1": .init(client: true, tool: true, other: true)])
        await service.connectionEnded(b)
        #expect(await service.holdKinds() == ["A1": .init(client: true, other: true)])
    }

    @Test func attachIsIdempotentPerHolderAndOneReleaseDropsIt() async throws {
        let service = make(WorkerBox())
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(params, holder: a, wantsRing: true)
        #expect(await service.holders(udid: "A1") == [a])
        try await service.release(params, holder: a)
        #expect(await service.isAttached("A1") == false)
    }

    @Test func aReleaseFromAConnectionWithoutAHoldChangesNothing() async throws {
        let service = make(WorkerBox())
        _ = try await service.attach(params, holder: a, wantsRing: true)
        try await service.release(params, holder: b)
        #expect(await service.isAttached("A1"))
        #expect(await service.holders(udid: "A1") == [a])
    }

    @Test func aDroppedConnectionReleasesItsHoldsOnEveryDevice() async throws {
        let service = make(WorkerBox())
        let other = SimulatorDeviceParams(sessionID: params.sessionID, udid: "B2")
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(other, holder: a, wantsRing: true)
        _ = try await service.attach(other, holder: b, wantsRing: true)
        await service.connectionEnded(a)
        #expect(await service.isAttached("A1") == false)
        #expect(await service.isAttached("B2"))
        #expect(await service.holders(udid: "B2") == [b])
    }

    @Test func aFailedFirstAttachRecordsNoHold() async throws {
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in StubWorker(helloFails: true) },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        await #expect(throws: (any Error).self) { _ = try await service.attach(params, holder: a, wantsRing: true) }
        #expect(await service.holders(udid: "A1").isEmpty)
    }

    /// A failed re-attach by a holder that already had one keeps that hold (it still owns it until it detaches).
    @Test func aFailedReattachKeepsTheExistingHold() async throws {
        let worker = StubWorker(holdRingStart: true)
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        // No framebuffer yet: the first attach sends no ringStart; the re-attach's (held, then cancelled) fails it.
        _ = try await service.attach(params, holder: a, wantsRing: true)
        await worker.setCapabilities(["framebuffer"])
        let reattach = Task { try await service.attach(params, holder: a, wantsRing: true) }
        await worker.waitUntilRingStartHeld()
        reattach.cancel()
        await worker.releaseRingStart()
        await #expect(throws: CancellationError.self) { _ = try await reattach.value }
        #expect(await service.holders(udid: "A1") == [a])
        #expect(await service.isAttached("A1"))
        await service.shutdownAll()
    }

    /// A first attach that fails after its worker registered (cancelled in ringStart) leaves no unheld worker behind.
    @Test func aFailedFirstAttachAfterRegistrationDetaches() async throws {
        let worker = StubWorker(holdRingStart: true, capabilities: ["framebuffer"])
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        let attaching = Task { try await service.attach(params, holder: a, wantsRing: true) }
        await worker.waitUntilRingStartHeld()
        attaching.cancel()
        await worker.releaseRingStart()
        await #expect(throws: CancellationError.self) { _ = try await attaching.value }
        #expect(await service.holders(udid: "A1").isEmpty)
        #expect(await service.isAttached("A1") == false)
        #expect(await worker.stopped)
    }

    /// A new holder whose attach fails (cancelled) is dropped; the existing holder keeps the device.
    @Test func aFailedJoinDropsOnlyTheJoinersHold() async throws {
        let worker = StubWorker(holdRingStart: true)
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        _ = try await service.attach(params, holder: a, wantsRing: true)
        await worker.setCapabilities(["framebuffer"])
        let join = Task { try await service.attach(params, holder: b, wantsRing: true) }
        await worker.waitUntilRingStartHeld()
        join.cancel()
        await worker.releaseRingStart()
        await #expect(throws: CancellationError.self) { _ = try await join.value }
        #expect(await service.holders(udid: "A1") == [a])
        #expect(await service.isAttached("A1"))
        await service.shutdownAll()
    }

    @Test func aConnectionEndingDuringItsAttachLeavesNothingAttached() async throws {
        let worker = StubWorker(holdCapabilities: true)
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose)
        let attaching = Task { try await service.attach(params, holder: a, wantsRing: true) }
        await worker.waitUntilHelloHeld()
        await service.connectionEnded(a)
        await worker.releaseCapabilities()
        await #expect(throws: ProtocolError.self) { _ = try await attaching.value }
        #expect(await service.isAttached("A1") == false)
        #expect(await worker.stopped)
    }

    /// Another client still holding the device: the leaving connection's in-flight attach fails, the worker stays.
    @Test func aConnectionEndingDuringItsAttachKeepsAnotherHoldersDevice() async throws {
        let worker = StubWorker(holdCapabilities: true)
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose)
        let first = Task { try await service.attach(params, holder: a, wantsRing: true) }
        await worker.waitUntilHelloHeld()
        let second = Task { try await service.attach(params, holder: b, wantsRing: true) }
        await waitForHolders(service, [a, b])
        await service.connectionEnded(a)
        await worker.releaseCapabilities()
        await #expect(throws: ProtocolError.self) { _ = try await first.value }
        _ = try await second.value
        #expect(await service.isAttached("A1"))
        #expect(await service.holders(udid: "A1") == [b])
        #expect(await worker.stopped == false)
        await service.shutdownAll()
    }

    /// Two sessions' tabs of one device on one connection hold it separately: one releasing keeps the worker; the
    /// last release tears it down.
    @Test func twoSessionsOnOneConnectionHoldTheDeviceSeparately() async throws {
        let workers = WorkerBox()
        let service = make(workers)
        let otherSession = SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s2"), udid: "A1")
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(otherSession, holder: a, wantsRing: true)
        try #require(workers.all.count == 1)
        #expect(await service.holds(udid: "A1").count == 2)
        try await service.release(params, holder: a)
        #expect(await service.isAttached("A1"))
        #expect(await workers.all[0].stopped == false)
        #expect(await service.holders(udid: "A1") == [a])
        // A repeat release of the released session: no-op, the other session's hold stays.
        try await service.release(params, holder: a)
        #expect(await service.isAttached("A1"))
        try await service.release(otherSession, holder: a)
        #expect(await service.isAttached("A1") == false)
        #expect(await workers.all[0].stopped)
    }

    @Test func aConnectionEndingDropsItsHoldsUnderEverySession() async throws {
        let workers = WorkerBox()
        let service = make(workers)
        let otherSession = SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s2"), udid: "A1")
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(otherSession, holder: a, wantsRing: true)
        await service.connectionEnded(a)
        #expect(await service.holds(udid: "A1").isEmpty)
        #expect(await service.isAttached("A1") == false)
        #expect(await workers.all[0].stopped)
    }

    @Test func aForcedDetachClearsEveryHold() async throws {
        let service = make(WorkerBox())
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(params, holder: b, wantsRing: true)
        try await service.detach(params)
        #expect(await service.holders(udid: "A1").isEmpty)
        #expect(await service.isAttached("A1") == false)
    }

    @Test func shutdownWhileHeldClearsEveryHold() async throws {
        let service = make(WorkerBox())
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(params, holder: b, wantsRing: true)
        try await service.shutdown(params)
        #expect(await service.holders(udid: "A1").isEmpty)
        #expect(await service.isAttached("A1") == false)
        // A later release by a former holder is a no-op, not an error.
        try await service.release(params, holder: a)
    }

    @Test func shutdownAllClearsEveryHold() async throws {
        let service = make(WorkerBox())
        _ = try await service.attach(params, holder: a, wantsRing: true)
        await service.shutdownAll()
        #expect(await service.holders(udid: "A1").isEmpty)
    }

    /// Bounded: the second attach must reach the actor and record its hold before the first one's hello resumes.
    private func waitForHolders(_ service: SimulatorService, _ expected: Set<UUID>) async {
        for _ in 0..<2000 {
            if await service.holders(udid: "A1") == expected { return }
            await Task.yield()
        }
        Issue.record("holders never reached \(expected)")
    }
}

/// Holds against the video lanes and input: a holder leaving a shared device loses only its own lane and input.
@Suite(.timeLimit(.minutes(1))) struct SimulatorHoldLaneTests {
    private let params = SimulatorDeviceParams(sessionID: SimulatorLanesTests.session, udid: "A1")
    private let a = UUID(), b = UUID()

    private func touch(_ seq: UInt64) -> SimulatorInputParams {
        SimulatorInputParams(sessionID: params.sessionID, udid: "A1", seq: seq,
                             events: [SimulatorTouch(phase: .down, x: 0.5, y: 0.5, pointer: 0)])
    }

    /// Service wired to the rig's lanes like `Daemon.makeSimulators`.
    private func make(_ worker: StubWorker, rig: SimulatorLanesTests.Rig) async -> SimulatorService {
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose,
                                       warmGrace: .zero)
        let lanes = rig.lanes
        await service.setOnDetach { udid in await lanes.detach(udid: udid) }
        await service.setOnRelease { released in await lanes.release(released) }
        return service
    }

    @Test func aHolderLeavingASharedDeviceLosesItsLaneAndInputOnly() async throws {
        let rig = SimulatorLanesTests.Rig()
        let worker = StubWorker()
        let service = await make(worker, rig: rig)
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(params, holder: b, wantsRing: true)
        let streamA = await rig.lanes.allocateStreamID(connection: a, udid: "A1", sessionID: params.sessionID)
        let streamB = await rig.lanes.allocateStreamID(connection: b, udid: "A1", sessionID: params.sessionID)
        _ = await rig.lanes.allocateStreamID(connection: a, udid: "B2", sessionID: params.sessionID)
        let inboxA = LaneInbox()
        let inboxB = LaneInbox()
        // A's first frame before B starts, always: B's keyframe then reaches A too (one group, A within its window), so
        // A may hold two. Under load this order came by itself and an exact count of one each never came true (#676).
        await rig.lanes.route(connection: a, data: rig.start(streamA), isRemote: false, topics: [], send: inboxA.send)
        try #require(await pollUntil { !inboxA.frames.isEmpty })
        await rig.lanes.route(connection: b, data: rig.start(streamB), isRemote: false, topics: [], send: inboxB.send)
        try #require(await pollUntil { !inboxB.frames.isEmpty })
        let lane = try #require(await rig.lanes.lane(for: "A1"))
        #expect(await lane.subscriberCount == 2)

        try await service.release(params, holder: a)
        #expect(await lane.subscriberCount == 1)
        #expect(await rig.lanes.streamCount(connection: a) == 1, "only A1's stream ends; A's B2 stream stays")
        #expect(await rig.lanes.streamCount(connection: b) == 1)
        // A's old stream id no longer reaches the lane.
        await rig.lanes.route(connection: a, data: rig.start(streamA, epoch: 2), isRemote: false, topics: [], send: inboxA.send)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await lane.subscriberCount == 1)
        #expect(inboxA.configs.count == 1)

        await #expect(throws: ProtocolError.self) { try await service.input(touch(1), connection: a) }
        try await service.input(touch(1), connection: b)
        #expect(await worker.requests.filter { $0.op == "touch" }.count == 1)
        #expect(await service.isAttached("A1"))
        await rig.lanes.detach(udid: "A1")
        await service.shutdownAll()
    }

    /// Two sessions of one connection on one device: one session releasing keeps the worker, the ring, the lane
    /// subscription, the stream and the connection's input (no `onRelease`); the other's release tears everything down.
    @Test func oneSessionReleasingKeepsTheConnectionsLaneAndInput() async throws {
        let rig = SimulatorLanesTests.Rig()
        let worker = StubWorker()
        let service = await make(worker, rig: rig)
        let otherSession = SimulatorDeviceParams(sessionID: SimulatorLanesTests.other, udid: "A1")
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(otherSession, holder: a, wantsRing: true)
        let stream = await rig.lanes.allocateStreamID(connection: a, udid: "A1", sessionID: params.sessionID)
        #expect(await rig.lanes.allocateStreamID(connection: a, udid: "A1", sessionID: otherSession.sessionID) == stream)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: a, data: rig.start(stream), isRemote: false, topics: [], send: inbox.send)
        try #require(await pollUntil { inbox.frames.count == 1 })
        let lane = try #require(await rig.lanes.lane(for: "A1"))

        #expect(await rig.lanes.streamSessions(connection: a, udid: "A1") == [params.sessionID, otherSession.sessionID])
        try await service.release(params, holder: a)
        #expect(await service.isAttached("A1"))
        #expect(await worker.stopped == false)
        // The released session left the stream: only the other session's topic admits it now.
        #expect(await rig.lanes.streamSessions(connection: a, udid: "A1") == [otherSession.sessionID])
        #expect(await rig.lanes.lane(for: "A1") != nil)
        #expect(await lane.subscriberCount == 1)
        #expect(await rig.lanes.streamCount(connection: a) == 1)
        #expect(inbox.stops.isEmpty)
        try await service.input(touch(1), connection: a)
        #expect(await worker.requests.filter { $0.op == "touch" }.count == 1)

        try await service.release(otherSession, holder: a)
        #expect(await service.isAttached("A1") == false)
        #expect(await worker.stopped)
        #expect(await pollUntil { inbox.stops == [.detached] })
    }

    /// A tab reopened (new hold) after its release while another holder kept the worker restarts its input at seq 1:
    /// the daemon forgets the released tab's last seq when the hold is new. A re-attach of a live hold keeps counting.
    @Test func aNewHoldRestartsItsInputSeqAndAReattachKeepsCounting() async throws {
        let rig = SimulatorLanesTests.Rig()
        let worker = StubWorker()
        let service = await make(worker, rig: rig)
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(params, holder: b, wantsRing: true)
        try await service.input(touch(1), connection: a)
        try await service.input(touch(2), connection: a)
        #expect(await pollUntil { await worker.requests.filter { $0.op == "touch" }.count == 2 })

        // Re-attach of the live hold: numbering continues, a repeated seq is still swallowed.
        _ = try await service.attach(params, holder: a, wantsRing: true)
        try await service.input(touch(2), connection: a)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await worker.requests.filter { $0.op == "touch" }.count == 2)

        // Release (b keeps the worker), reopen: seq 1 reaches the worker.
        try await service.release(params, holder: a)
        #expect(await service.isAttached("A1"))
        _ = try await service.attach(params, holder: a, wantsRing: true)
        try await service.input(touch(1), connection: a)
        #expect(await pollUntil { await worker.requests.filter { $0.op == "touch" }.count == 3 })
        await service.shutdownAll()
    }

    /// Each session's tab on one connection numbers its input from 1: one never swallows the other's batches.
    @Test func twoSessionsOnOneConnectionNumberInputIndependently() async throws {
        let rig = SimulatorLanesTests.Rig()
        let worker = StubWorker()
        let service = await make(worker, rig: rig)
        let otherSession = SimulatorDeviceParams(sessionID: SimulatorLanesTests.other, udid: "A1")
        _ = try await service.attach(params, holder: a, wantsRing: true)
        _ = try await service.attach(otherSession, holder: a, wantsRing: true)
        try await service.input(touch(1), connection: a)
        try await service.input(SimulatorInputParams(sessionID: otherSession.sessionID, udid: "A1", seq: 1,
                                                     events: [SimulatorTouch(phase: .down, x: 0.5, y: 0.5, pointer: 0)]),
                                connection: a)
        try await service.input(touch(1), connection: a)   // a repeat of the first session's seq: ignored
        #expect(await pollUntil { await worker.requests.filter { $0.op == "touch" }.count == 2 })
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await worker.requests.filter { $0.op == "touch" }.count == 2)
        await service.shutdownAll()
    }

    /// The last hold's detach parks in the lane teardown; a new attach racing it fails and runs its own (overlapping)
    /// detach. That second detach finishing must not clear the first one's `detaching` marker: a start is still
    /// answered `stop(.detached)` and makes no lane until the first teardown ends.
    @Test func anOverlappingDetachKeepsTheFirstDetachsMarker() async throws {
        let rig = SimulatorLanesTests.Rig(bank: FakeEncoderBank { $0.holdStop() })
        let worker = StubWorker()
        let service = await make(worker, rig: rig)
        _ = try await service.attach(params, holder: a, wantsRing: true)
        let stream = await rig.lanes.allocateStreamID(connection: a, udid: "A1", sessionID: params.sessionID)
        let first = LaneInbox()
        await rig.lanes.route(connection: a, data: rig.start(stream), isRemote: false, topics: [], send: first.send)
        try #require(await pollUntil { first.frames.count == 1 })

        let releasing = Task { try await service.release(params, holder: a) }
        try #require(await pollUntil { rig.bank.all.first?.isStopHeld == true })
        // B joins the still-registered worker; its ring read sees the detach and fails, detaching again.
        await #expect(throws: ProtocolError.self) { _ = try await service.attach(params, holder: b, wantsRing: true) }
        #expect(await service.holders(udid: "A1").isEmpty)

        let late = LaneInbox()
        await rig.lanes.route(connection: a, data: rig.start(stream, epoch: 2), isRemote: false, topics: [], send: late.send)
        #expect(await pollUntil { late.stops == [.detached] })
        #expect(await rig.lanes.lane(for: "A1") == nil)
        #expect(rig.made.count("A1") == 1)

        rig.bank.all.forEach { $0.releaseStop() }
        try await releasing.value
        #expect(await service.isAttached("A1") == false)
        #expect(await worker.stopped)
    }
}
