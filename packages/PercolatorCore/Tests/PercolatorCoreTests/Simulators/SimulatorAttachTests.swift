import Darwin
import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorSimWorkerKit
import Testing
@testable import PercolatorCore

/// `simulator.attach`'s payload: the worker's frame ring (`ringStart`) handed to local connections only, and the ring's
/// name unlinked by the service whenever it forgets the ring.
@Suite(.timeLimit(.minutes(1))) struct SimulatorAttachTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private let stream: UInt32 = SimulatorWire.streamFlag | 5

    private func device(_ udid: String = "A1") -> SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: udid) }

    private func make(_ worker: any SimWorking, ringStopBudget: Duration = .seconds(2),
                      warmGrace: Duration = SimulatorService.warmGrace,
                      ringStopClock: any Clock<Duration> = ContinuousClock()) -> SimulatorService {
        SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                         validator: SimulatorProvider.validateLoose, ringStopBudget: ringStopBudget, warmGrace: warmGrace,
                         ringStopClock: ringStopClock)
    }

    private func expectUnavailable(_ message: String, sourceLocation: SourceLocation = #_sourceLocation,
                                   _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected simulatorUnavailable", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable, sourceLocation: sourceLocation)
            #expect(error.message.contains(message), sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        }
    }

    /// A real ring (so unlinking is observable through `shm_open`).
    private func ring(epoch: UInt32 = 1) throws -> FrameRingWriter {
        try FrameRingWriter(name: FrameRingWriter.makeName(pid: getpid()), width: 4, height: 2, bytesPerRow: 16,
                            orientationDegrees: 0, epoch: epoch, registry: RingRegistry())
    }

    private func reply(_ ring: FrameRingWriter, orientation: Int = 90) -> [String: String] {
        ["name": ring.name, "width": String(ring.width), "height": String(ring.height), "bytesPerRow": String(ring.bytesPerRow),
         "slots": "3", "orientationDegrees": String(orientation), "epoch": String(ring.epoch)]
    }

    private func framebufferWorker(_ ring: FrameRingWriter) async -> StubWorker {
        let worker = StubWorker(capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: reply(ring))
        return worker
    }

    private func isLinked(_ name: String) -> Bool {
        guard let reader = try? FrameRing(name: name) else { return false }
        reader.close()
        return true
    }

    private func ops(_ worker: StubWorker) async -> [String] { await worker.requests.map(\.op) }

    @Test func aLocalAttachGetsTheRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        let attached = try await service.attach(device(), wantsRing: true, streamID: stream)
        #expect(attached == SimulatorAttached(udid: "A1", streamID: stream, width: 4, height: 2, orientationDegrees: 90,
                                              ringName: ring.name))
        #expect(await ops(worker) == ["ringStart"])
        #expect(await service.ring(udid: "A1")?.epoch == 1)
    }

    @Test func aRemoteAttachNeverSeesTheRingName() async throws {
        let ring = try ring()
        defer { ring.close() }
        let service = make(await framebufferWorker(ring))
        let attached = try await service.attach(device(), wantsRing: false, streamID: stream)
        #expect(attached == SimulatorAttached(udid: "A1", streamID: stream, width: 4, height: 2, orientationDegrees: 90,
                                              ringName: nil))
    }

    @Test func withoutTheFramebufferCapabilityThereIsNoRing() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let service = make(worker)
        let attached = try await service.attach(device(), wantsRing: true, streamID: stream)
        #expect(attached == SimulatorAttached(udid: "A1", streamID: stream, width: 0, height: 0, orientationDegrees: 0, ringName: nil))
        #expect(await ops(worker).isEmpty)
        #expect(await service.isAttached("A1"))
    }

    @Test func anUnavailableWorkerAttachesWithoutARing() async throws {
        let service = make(UnavailableWorker())
        let attached = try await service.attach(device(), wantsRing: true, streamID: stream)
        #expect(attached.ringName == nil)
        #expect(attached.width == 0)
        #expect(await service.isAttached("A1"))
    }

    @Test func aRefusedOrGarbledRingStartLeavesNoRing() async throws {
        let worker = StubWorker(capabilities: ["framebuffer"])
        await worker.setReply("ringStart", ok: false, message: "frame timed out")
        let service = make(worker)
        #expect(try await service.attach(device(), wantsRing: true, streamID: stream).ringName == nil)
        #expect(await service.isAttached("A1"))
        // ok but no usable fields.
        await worker.setReply("ringStart", result: ["name": "/x", "width": "four"])
        #expect(try await service.attach(device(), wantsRing: true, streamID: stream).ringName == nil)
        await worker.setThrowing("ringStart")
        #expect(try await service.attach(device(), wantsRing: true, streamID: stream).ringName == nil)
        #expect(await service.ring(udid: "A1") == nil)
    }

    @Test func aSecondConnectionsAttachGetsTheSameRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        let first = try await service.attach(device(), wantsRing: true, streamID: stream)
        let second = try await service.attach(device(), wantsRing: true, streamID: SimulatorWire.streamFlag | 6)
        #expect(first.ringName == ring.name)
        #expect(second.ringName == ring.name)
        #expect(second.streamID == SimulatorWire.streamFlag | 6)
        #expect(await ops(worker) == ["ringStart", "ringStart"])
        #expect(isLinked(ring.name))
    }

    @Test func aRestartedWorkersNewRingReplacesTheOldOne() async throws {
        let old = try ring(epoch: 1)
        defer { old.close() }
        let new = try ring(epoch: 2)
        defer { new.close() }
        let worker = await framebufferWorker(old)
        let service = make(worker)
        #expect(try await service.attach(device(), wantsRing: true, streamID: stream).ringName == old.name)
        // The worker crashed (SIGKILL leaves its ring linked) and the relaunched child made a new ring.
        await worker.setReply("ringStart", result: reply(new))
        #expect(try await service.attach(device(), wantsRing: true, streamID: stream).ringName == new.name)
        #expect(await service.ring(udid: "A1")?.epoch == 2)
        #expect(!isLinked(old.name))
        #expect(isLinked(new.name))
    }

    @Test func aRingStartFailingOnACrashedWorkerForgetsAndUnlinksTheRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        await worker.setThrowing("ringStart")
        await worker.setStatus(.restarting)
        #expect(try await service.attach(device(), wantsRing: true, streamID: stream).ringName == nil)
        #expect(await service.ring(udid: "A1") == nil)
        #expect(!isLinked(ring.name))
    }

    @Test func aRingStartFailingOnALiveWorkerKeepsTheNameLinked() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        await worker.setReply("ringStart", ok: false, message: "frame timed out")
        #expect(try await service.attach(device(), wantsRing: true, streamID: stream).ringName == nil)
        #expect(await service.ring(udid: "A1") == nil)
        // The worker (still running) owns its ring; only a dead worker's name is unlinked by the daemon.
        #expect(isLinked(ring.name))
    }

    @Test func detachStopsTheRingThenUnlinksIt() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        try await service.detach(device())
        #expect(await ops(worker) == ["ringStart", "ringStop"])
        #expect(await worker.stopped)
        #expect(await service.ring(udid: "A1") == nil)
        #expect(!isLinked(ring.name))
    }

    @Test func detachWithoutARingSendsNoRingStop() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        try await service.detach(device())
        #expect(await ops(worker).isEmpty)
    }

    // MARK: Tool holds (#291): attach without starting the frame ring

    @Test func aToolAttachStartsNoRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        let attached = try await service.attach(device(), holder: UUID(), wantsRing: false, startsRing: false, streamID: stream)
        #expect(attached == SimulatorAttached(udid: "A1", streamID: stream, width: 0, height: 0, orientationDegrees: 0, ringName: nil))
        #expect(await ops(worker).isEmpty)
        #expect(await service.ring(udid: "A1") == nil)
        #expect(await service.isAttached("A1"))
    }

    @Test func aUIAttachAfterAToolAttachStartsTheRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        _ = try await service.attach(device(), holder: UUID(), wantsRing: false, startsRing: false, streamID: stream)
        let ui = try await service.attach(device(), holder: UUID(), wantsRing: true, streamID: stream)
        #expect(ui.ringName == ring.name)
        #expect(await ops(worker) == ["ringStart"])
    }

    @Test func aToolAttachAfterAUIAttachLeavesTheRingRunning() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        let ui = UUID(), tool = UUID()
        _ = try await service.attach(device(), holder: ui, wantsRing: true, streamID: stream)
        _ = try await service.attach(device(), holder: tool, wantsRing: false, startsRing: false, streamID: stream)
        #expect(await ops(worker) == ["ringStart"])
        // The tool leaving keeps the UI holder's ring; the UI's last hold stops it.
        try await service.release(device(), holder: tool)
        #expect(await ops(worker) == ["ringStart"])
        #expect(await service.ring(udid: "A1")?.name == ring.name)
        #expect(isLinked(ring.name))
        try await service.release(device(), holder: ui)
        #expect(await ops(worker) == ["ringStart", "ringStop"])
        #expect(!isLinked(ring.name))
    }

    @Test func theLastToolHoldReleasedSendsNoRingStop() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        // Zero grace: the release stops the worker at once (warm grace: `SimulatorWarmGraceTests`).
        let service = make(worker, warmGrace: .zero)
        let tool = UUID()
        _ = try await service.attach(device(), holder: tool, wantsRing: false, startsRing: false, streamID: stream)
        try await service.release(device(), holder: tool)
        #expect(await ops(worker).isEmpty)
        #expect(await worker.stopped)
        #expect(!(await service.isAttached("A1")))
    }

    @Test func shutdownAllUnlinksEveryRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let service = make(await framebufferWorker(ring))
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        await service.shutdownAll()
        #expect(await service.ring(udid: "A1") == nil)
        #expect(!isLinked(ring.name))
    }

    @Test func detachRacingAnInFlightRingStartUnlinksItsRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = StubWorker(holdRingStart: true, capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: reply(ring))
        let service = make(worker)
        let attach = Task { try await service.attach(device(), wantsRing: true, streamID: stream) }
        await worker.waitUntilRingStartHeld()
        try await service.detach(device())
        await worker.releaseRingStart()
        await expectUnavailable("detached while attaching") { _ = try await attach.value }
        #expect(!isLinked(ring.name))
        #expect(await service.ring(udid: "A1") == nil)
    }

    @Test func shutdownAllRacingAnInFlightRingStartUnlinksItsRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = StubWorker(holdRingStart: true, capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: reply(ring))
        let service = make(worker)
        let attach = Task { try await service.attach(device(), wantsRing: true, streamID: stream) }
        await worker.waitUntilRingStartHeld()
        await service.shutdownAll()
        await worker.releaseRingStart()
        await expectUnavailable("shutting down") { _ = try await attach.value }
        #expect(!isLinked(ring.name))
        #expect(await service.ring(udid: "A1") == nil)
    }

    @Test func detachRacingTheCapabilitiesCheckFailsTheAttach() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let service = make(worker)
        try await service.attach(device())
        await worker.holdNextCapabilities()
        let attach = Task { try await service.attach(device(), wantsRing: true, streamID: stream) }
        await worker.waitUntilHelloHeld()
        try await service.detach(device())
        await worker.releaseCapabilities()
        await expectUnavailable("detached while attaching") { _ = try await attach.value }
    }

    @Test func shutdownAllRacingTheCapabilitiesCheckFailsTheAttach() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let service = make(worker)
        try await service.attach(device())
        await worker.holdNextCapabilities()
        let attach = Task { try await service.attach(device(), wantsRing: true, streamID: stream) }
        await worker.waitUntilHelloHeld()
        await service.shutdownAll()
        await worker.releaseCapabilities()
        await expectUnavailable("shutting down") { _ = try await attach.value }
    }

    @Test func aWedgedRingStopIsBoundedByTheBudget() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = StubWorker(hangRingStop: true, capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: reply(ring))
        let clock = ManualClock()
        let service = make(worker, ringStopBudget: .milliseconds(100), ringStopClock: clock)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        let detached = Atomic(false)
        let detach = Task {
            try await service.detach(device())
            detached.store(true, ordering: .releasing)
        }
        await clock.waitForSleepers(1) // the budget runs: the hung ringStop holds the detach
        clock.advance(by: .milliseconds(99))
        #expect(clock.sleeperCount == 1 && !detached.load(ordering: .acquiring), "not before the budget")
        clock.advance(by: .milliseconds(1))
        try #require(try await untilCancelled(detach) != nil)
        #expect(await worker.stopped)
        #expect(!isLinked(ring.name))
    }

    @Test func losingTheFramebufferCapabilityUnlinksTheRecordedRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        // The worker crashed and its relaunch re-helloed with nothing.
        await worker.setCapabilities([])
        await worker.setStatus(.restarting)
        #expect(try await service.attach(device(), wantsRing: true, streamID: stream).ringName == nil)
        #expect(await service.ring(udid: "A1") == nil)
        #expect(!isLinked(ring.name))
    }

    @Test func aCancelledAttachPropagatesCancellation() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = StubWorker(holdRingStart: true, capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: reply(ring))
        let service = make(worker)
        let attach = Task { try await service.attach(device(), wantsRing: true, streamID: stream) }
        await worker.waitUntilRingStartHeld()
        attach.cancel()
        await worker.releaseRingStart()
        await #expect(throws: CancellationError.self) { _ = try await attach.value }
        #expect(await service.ring(udid: "A1") == nil)
    }

    @Test func theOldAttachFormStartsNoRing() async throws {
        let ring = try ring()
        defer { ring.close() }
        let worker = await framebufferWorker(ring)
        let service = make(worker)
        try await service.attach(device())
        #expect(await ops(worker).isEmpty)
        #expect(await service.isAttached("A1"))
    }

    /// The worker resized (new ring, epoch 2) without the service hearing of it: a reader that found its ring stale
    /// asks the service, which re-reads the ring and unlinks the stale recorded name; detach later unlinks the new one.
    @Test func aStaleRingIsRefreshedAndTheOldNameUnlinked() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let second = try ring(epoch: 2)
        defer { second.close() }
        let worker = await framebufferWorker(first)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        await worker.setReply("ringStart", result: reply(second))
        let refreshed = await service.refreshRingIfStale(udid: "A1", staleEpoch: 1)
        #expect(refreshed?.name == second.name && refreshed?.epoch == 2)
        #expect(!isLinked(first.name))
        #expect(await service.ring(udid: "A1")?.name == second.name)
        // Another reader of the same stale ring: already refreshed, no second ringStart.
        #expect(await service.refreshRingIfStale(udid: "A1", staleEpoch: 1)?.name == second.name)
        #expect(await ops(worker) == ["ringStart", "ringStart"])
        try await service.detach(device())
        #expect(!isLinked(second.name))
        #expect(await service.refreshRingIfStale(udid: "A1", staleEpoch: 2) == nil)
    }

    /// Two `ringStart`s in flight whose replies resume out of order: the older reply (sent first, held) never replaces
    /// the newer recorded ring nor unlinks it; it gets the recorded ring back and its own retired name is unlinked.
    @Test func anOutOfOrderOlderRingStartReplyKeepsTheNewerRing() async throws {
        let older = try ring(epoch: 1)
        defer { older.close() }
        let newer = try ring(epoch: 2)
        defer { newer.close() }
        let worker = StubWorker(holdRingStart: true, capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: reply(older))
        let service = make(worker)
        let first = Task { try await service.attach(device(), wantsRing: true, streamID: stream) }
        await worker.waitUntilRingStartHeld()
        await worker.setReply("ringStart", result: reply(newer))
        let second = try await service.attach(device(), wantsRing: true, streamID: stream)
        #expect(second.ringName == newer.name)
        await worker.releaseRingStart()
        let late = try await first.value
        #expect(late.ringName == newer.name, "the stale reply answers with the recorded ring")
        #expect(await service.ring(udid: "A1")?.name == newer.name)
        #expect(isLinked(newer.name))
        #expect(!isLinked(older.name))
        try await service.detach(device())
        #expect(!isLinked(newer.name))
    }

    /// A relaunched worker numbers its rings from epoch 1 again: a lower epoch from a newer request is still recorded.
    @Test func aRelaunchedWorkersLowerEpochRingIsRecorded() async throws {
        let crashed = try ring(epoch: 5)
        defer { crashed.close() }
        let relaunched = try ring(epoch: 1)
        defer { relaunched.close() }
        let worker = await framebufferWorker(crashed)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        await worker.setReply("ringStart", result: reply(relaunched))
        let refreshed = await service.refreshRingIfStale(udid: "A1", staleEpoch: 5)
        #expect(refreshed?.name == relaunched.name)
        #expect(await service.ring(udid: "A1")?.name == relaunched.name)
        #expect(!isLinked(crashed.name))
        try await service.detach(device())
    }

    /// The production `RingSource`: maps the recorded ring; once the worker retires it (successor epoch stamped), it
    /// asks the service for the new ring and maps that.
    @Test func theServiceRingSourceFollowsARetiredRing() async throws {
        let first = try ring(epoch: 1)
        let second = try ring(epoch: 2)
        defer { second.close() }
        let worker = await framebufferWorker(first)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        let source = try #require(await ServiceRingSource.open(udid: "A1", service: service))
        defer { source.close() }
        #expect(source.epoch == 1)
        #expect(await source.refresh() == false)
        await worker.setReply("ringStart", result: reply(second))
        first.retire(successorEpoch: 2)
        #expect(await source.refresh() == true)
        #expect(source.epoch == 2)
        #expect(second.publish(PercolatorSimWorkerKit.Frame(width: 4, height: 2, bytesPerRow: 16, pixels: Data(repeating: 7, count: 32)),
                               orientationDegrees: 0))
        #expect(source.latest()?.pixels.first == 7)
        #expect(source.frameCounter == 1)
        try await service.detach(device())
    }

    /// Watchdog stage 3: a crashed worker never retires its ring (no successor epoch), so the remap re-reads it with
    /// `ringStart` (which relaunches the worker) and maps the new ring; a fused worker is left alone (no `ringStart`).
    @Test func theServiceRingSourceRemapsACrashedWorkersRing() async throws {
        let first = try ring(epoch: 1)
        let second = try ring(epoch: 2)
        defer { second.close() }
        let worker = await framebufferWorker(first)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        let source = try #require(await ServiceRingSource.open(udid: "A1", service: service))
        defer { source.close() }
        #expect(await source.workerRunning())
        await worker.setStatus(.fused)
        #expect(await !source.workerRunning())
        #expect(await source.remap() == false)
        #expect(await ops(worker) == ["ringStart"])
        await worker.setStatus(.restarting)
        await worker.setReply("ringStart", result: reply(second))
        #expect(await source.remap() == true)
        #expect(source.epoch == 2)
        #expect(await ops(worker) == ["ringStart", "ringStart"])
        #expect(!isLinked(first.name))
        // A live worker whose ring is fine: same ring back, nothing remapped.
        await worker.setStatus(.running)
        #expect(await source.remap() == false)
        #expect(source.epoch == 2)
        // It did ask the worker (a further `ringStart`), and the answer, the same ring, is still linked and mapped.
        #expect(await ops(worker) == ["ringStart", "ringStart", "ringStart"])
        #expect(isLinked(second.name))
        try await service.detach(device())
        #expect(await source.workerRunning() == false)
        #expect(await source.remap() == false)
    }

    /// The watchdog's `followRecorded`: the service records a ring later (a client re-attach) than the one mapped; the
    /// source maps it without a `ringStart` of its own. Same ring recorded → nothing.
    @Test func theServiceRingSourceFollowsARingRecordedLater() async throws {
        let first = try ring(epoch: 1)
        let second = try ring(epoch: 2)
        defer { second.close() }
        let worker = await framebufferWorker(first)
        let service = make(worker)
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        let source = try #require(await ServiceRingSource.open(udid: "A1", service: service))
        defer { source.close() }
        #expect(await source.followRecorded() == false)
        await worker.setReply("ringStart", result: reply(second))
        _ = try await service.attach(device(), wantsRing: true, streamID: stream)
        #expect(await ops(worker) == ["ringStart", "ringStart"])
        #expect(await source.followRecorded() == true)
        #expect(source.epoch == 2)
        #expect(await source.followRecorded() == false)
        #expect(await ops(worker) == ["ringStart", "ringStart"])
        try await service.detach(device())
        #expect(await source.followRecorded() == false)
    }

    /// A hung `simctl list` is one list however many callers ask (and however long it hangs): no new list per caller.
    /// Once it completes the cache is valid from that moment.
    /// The cache's clock is frozen (`FrozenNow`): only `jump` ages it, never a slow machine (#465).
    @Test func concurrentBootStateCallersShareOneInFlightList() async throws {
        let simctl = HeldListSimctl(Data(SimulatorProviderTests.listJSON.utf8))
        let now = FrozenNow()
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose, bootStateMaxAge: .milliseconds(500),
                                       bootStateNow: now.now)
        async let first = service.isBooted(udid: "A1")
        try #require(await pollUntil { simctl.started == 1 })
        async let second = service.isBooted(udid: "B2")
        async let third = service.isBooted(udid: "A1")
        try #require(await pollUntil { await service.bootListWaiters == 2 })
        // Callers keep arriving while the list hangs.
        async let late = service.isBooted(udid: "Z9")
        try #require(await pollUntil { await service.bootListWaiters == 3 })
        // Past the max age: an old cache keyed on the start time would have expired and listed again.
        now.jump(.milliseconds(700))
        async let later = service.isBooted(udid: "A1")
        try #require(await pollUntil { await service.bootListWaiters == 4 })
        #expect(simctl.started == 1)
        simctl.release()
        let results = await (first, second, third, late, later)
        #expect(results.0 && !results.1 && results.2 && !results.3 && results.4)
        #expect(simctl.started == 1)
        #expect(await service.bootListWaiters == 0)
        // The cache runs from completion, not from the (long ago) start of the list: no further list now.
        #expect(await service.isBooted(udid: "A1"))
        #expect(simctl.started == 1)
        // A max age after the completion it expires: the next caller lists again.
        now.jump(.milliseconds(500))
        async let expired = service.isBooted(udid: "A1")
        try #require(await pollUntil { simctl.started == 2 })
        simctl.release()
        #expect(await expired)
    }

    /// `isBooted` (the lane watchdog's booted source): the device list, cached ≤ `bootStateMaxAge`; a failing
    /// `simctl list` counts as booted (never suppresses recovery); an unknown udid is not booted.
    @Test func bootStateComesFromTheDeviceListCached() async throws {
        let list = Data(SimulatorProviderTests.listJSON.utf8)
        let simctl = FakeSimctl(script: [.success(list), .success(list), .failure(SimctlError.timedOut)])
        // A long max age: a loaded machine must not expire the cache between these calls.
        let cached = SimulatorService(simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(),
                                      validator: SimulatorProvider.validateLoose, bootStateMaxAge: .seconds(3600))
        #expect(await cached.isBooted(udid: "A1"))
        #expect(await !cached.isBooted(udid: "B2"))
        #expect(await !cached.isBooted(udid: "Z9"))
        #expect(simctl.calls.count == 1)
        let fresh = SimulatorService(simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(),
                                     validator: SimulatorProvider.validateLoose, bootStateMaxAge: .zero)
        #expect(await !fresh.isBooted(udid: "B2"))
        #expect(await fresh.isBooted(udid: "B2"))
        #expect(simctl.calls.count == 3)
    }

    @Test func detachAndShutdownAllRunTheDetachHook() async throws {
        let service = make(StubWorker())
        let seen = DetachLog()
        await service.setOnDetach { udid in seen.append(udid) }
        try await service.attach(device("A1"))
        try await service.attach(device("B2"))
        try await service.detach(device("A1"))
        #expect(seen.all == ["A1"])
        await service.shutdownAll()
        #expect(seen.all.sorted() == ["A1", "B2"])
    }

    /// While the detach hook runs (the lanes tearing down), the service already forgot the ring: a lane opened across
    /// that await can't map the dying ring.
    @Test func theRingIsForgottenBeforeTheDetachHookRuns() async throws {
        let first = try ring()
        let second = try ring()
        defer {
            first.close()
            second.close()
        }
        let workers = [await framebufferWorker(first), await framebufferWorker(second)]
        let index = AttachCounter()
        let shared = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in workers[min(index.next(), 1)] },
                                      attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        let seen = DetachLog()
        await shared.setOnDetach { udid in
            let ring = await shared.ring(udid: udid)
            seen.append(ring == nil ? "\(udid):none" : "\(udid):ring")
        }
        _ = try await shared.attach(device("A1"), wantsRing: true, streamID: stream)
        try await shared.detach(device("A1"))
        _ = try await shared.attach(device("A1"), wantsRing: true, streamID: stream)
        await shared.shutdownAll()
        #expect(seen.all == ["A1:none", "A1:none"])
    }
}

final class AttachCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = -1
    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}

final class DetachLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ udid: String) { lock.withLock { items.append(udid) } }
    var all: [String] { lock.withLock { items } }
}

/// `RequestHandler` routes `simulator.attach` with the connection: local connections get the ring name, remote ones
/// never; the stream id comes from the injected provider.
@Suite(.timeLimit(.minutes(1))) struct SimulatorAttachRoutingTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(UUID, String)] = []
        func record(_ connection: UUID, _ udid: String) { lock.withLock { items.append((connection, udid)) } }
        var all: [(UUID, String)] { lock.withLock { items } }
    }

    @Test func localGetsTheRingRemoteNever() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let ring = try FrameRingWriter(name: FrameRingWriter.makeName(pid: getpid()), width: 4, height: 2, bytesPerRow: 16,
                                       orientationDegrees: 0, epoch: 1, registry: RingRegistry())
        defer { ring.close() }
        let worker = StubWorker(capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: ["name": ring.name, "width": "4", "height": "2", "bytesPerRow": "16",
                                                   "slots": "3", "orientationDegrees": "0", "epoch": "1"])
        let simulators = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker },
                                          attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        let calls = Calls()
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            simulators: simulators, simulatorStreamID: { connection, udid, session in
                #expect(session.local == "s")
                calls.record(connection, udid)
                return SimulatorWire.streamFlag | 9
            })
        let session = SessionID(host: ManagerFixture.host, local: "s")
        let request = Request.simulatorAttach(SimulatorDeviceParams(sessionID: session, udid: "A1"))
        let local = UUID()
        let remote = UUID()
        #expect(await handler.handle(request, connection: local, isRemote: false) == .simulatorAttached(SimulatorAttached(
            udid: "A1", streamID: SimulatorWire.streamFlag | 9, width: 4, height: 2, orientationDegrees: 0, ringName: ring.name)))
        #expect(await handler.handle(request, connection: remote, isRemote: true) == .simulatorAttached(SimulatorAttached(
            udid: "A1", streamID: SimulatorWire.streamFlag | 9, width: 4, height: 2, orientationDegrees: 0, ringName: nil)))
        #expect(calls.all.map(\.0) == [local, remote])
        #expect(calls.all.map(\.1) == ["A1", "A1"])
        await simulators.shutdownAll()
    }

    /// A tool (scoped) connection holds the device without starting the frame ring (nobody would read it); a UI
    /// connection attaching later starts it.
    @Test func aToolAttachStartsNoRingAndALaterLocalAttachDoes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let ring = try FrameRingWriter(name: FrameRingWriter.makeName(pid: getpid()), width: 4, height: 2, bytesPerRow: 16,
                                       orientationDegrees: 0, epoch: 1, registry: RingRegistry())
        defer { ring.close() }
        let worker = StubWorker(capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: ["name": ring.name, "width": "4", "height": "2", "bytesPerRow": "16",
                                                   "slots": "3", "orientationDegrees": "0", "epoch": "1"])
        let simulators = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker },
                                          attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
                                     hostID: ManagerFixture.host, gate: .test, simulators: simulators,
                                     simulatorStreamID: { _, _, _ in SimulatorWire.streamFlag | 9 })
        let session = SessionID(host: ManagerFixture.host, local: "s")
        let scope = ToolScope(sessionID: session, agentID: AgentID(host: ManagerFixture.host, local: "a"))
        let request = Request.simulatorAttach(SimulatorDeviceParams(sessionID: session, udid: "A1"))
        #expect(await handler.handle(request, connection: UUID(), isRemote: false, scope: scope) == .simulatorAttached(
            SimulatorAttached(udid: "A1", streamID: SimulatorWire.streamFlag | 9, width: 0, height: 0, orientationDegrees: 0,
                              ringName: nil)))
        #expect(await worker.requests.map(\.op).isEmpty)
        #expect(await handler.handle(request, connection: UUID(), isRemote: false, scope: nil) == .simulatorAttached(
            SimulatorAttached(udid: "A1", streamID: SimulatorWire.streamFlag | 9, width: 4, height: 2, orientationDegrees: 0,
                              ringName: ring.name)))
        #expect(await worker.requests.map(\.op) == ["ringStart"])
        await simulators.shutdownAll()
    }

    @Test func theDefaultStreamIDIsAVideoStream() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let simulators = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in StubWorker() },
                                          attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
                                     hostID: ManagerFixture.host, gate: .test, simulators: simulators)
        let request = Request.simulatorAttach(SimulatorDeviceParams(sessionID: SessionID(host: ManagerFixture.host, local: "s"), udid: "A1"))
        guard case .simulatorAttached(let attached) = await handler.handle(request) else { Issue.record("expected attached"); return }
        #expect(SimulatorWire.isVideoStream(attached.streamID))
        #expect(attached.ringName == nil)
        await simulators.shutdownAll()
    }

    /// A failed attach (here: a udid the validator refuses) allocates no stream id, so garbage udids can't grow the map.
    @Test func aFailedAttachAllocatesNoStream() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let simulators = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in StubWorker() },
                                          attachments: RecordingAttacher(), validator: SimulatorProvider.validateUUID)
        let lanes = SimulatorLanes(makeLane: { _ in nil })
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            simulators: simulators,
            simulatorStreamID: { await lanes.allocateStreamID(connection: $0, udid: $1, sessionID: $2) })
        let session = SessionID(host: ManagerFixture.host, local: "s")
        for udid in ["not-a-udid", "garbage", "zz"] {
            let response = await handler.handle(.simulatorAttach(SimulatorDeviceParams(sessionID: session, udid: udid)),
                                                connection: UUID(), isRemote: false)
            guard case .failure = response else { Issue.record("expected failure for \(udid): \(response)"); continue }
        }
        #expect(await lanes.streamCount() == 0)
        await simulators.shutdownAll()
    }

    /// Wire holds are per connection: one client's `simulator.detach` (e.g. its tab closed) leaves another client's device
    /// attached; the other client's connection ending detaches it.
    @Test func detachFromOneConnectionKeepsAnotherConnectionsDevice() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let worker = StubWorker()
        let simulators = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker },
                                          attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose,
                                          warmGrace: .zero)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
                                     hostID: ManagerFixture.host, gate: .test, simulators: simulators)
        let params = SimulatorDeviceParams(sessionID: SessionID(host: ManagerFixture.host, local: "s"), udid: "A1")
        let c1 = UUID()
        let c2 = UUID()
        for connection in [c1, c2] {
            guard case .simulatorAttached = await handler.handle(.simulatorAttach(params), connection: connection, isRemote: false,
                                                                 scope: nil) else { Issue.record("expected attached"); return }
        }
        #expect(await handler.handle(.simulatorDetach(params), connection: c1, isRemote: false, scope: nil) == .accepted)
        #expect(await simulators.isAttached("A1"))
        #expect(await worker.stopped == false)
        await handler.connectionEnded(c2)
        #expect(await simulators.isAttached("A1") == false)
        #expect(await worker.stopped)
    }
}

/// A `SimctlRunning` whose `list` call parks until `release()`; counts the calls started.
/// A `ContinuousClock` reading that only moves on `jump`.
private final class FrozenNow: @unchecked Sendable {
    private let lock = NSLock()
    private let base = ContinuousClock.now
    private var offset = Duration.zero
    var now: @Sendable () -> ContinuousClock.Instant { { self.lock.withLock { self.base + self.offset } } }
    func jump(_ duration: Duration) { lock.withLock { offset += duration } }
}

private final class HeldListSimctl: SimctlRunning, @unchecked Sendable {
    private let lock = NSLock()
    private let output: Data
    private var count = 0
    private var open = false
    private var parked: [CheckedContinuation<Void, Never>] = []

    init(_ output: Data) { self.output = output }

    var started: Int { lock.withLock { count } }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            open = true
            defer { parked = [] }
            return parked
        }
        waiting.forEach { $0.resume() }
    }

    func run(_ arguments: [String]) async throws -> Data {
        lock.withLock { count += 1 }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let proceed = lock.withLock { () -> Bool in
                if open { return true }
                parked.append(continuation)
                return false
            }
            if proceed { continuation.resume() }
        }
        return output
    }
}
