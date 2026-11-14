import Darwin
import Foundation
import PercolatorProtocol
@testable import PercolatorSimWorkerKit
import Synchronization
import Testing
@testable import PercolatorCore

/// #352: after the last hold goes, the worker stays alive (warm, ring stopped) for `warmGrace`; a re-attach inside it
/// reuses the worker (no spawn, no hello) and restarts only the ring; past it the normal teardown runs.
@Suite(.timeLimit(.minutes(1))) struct SimulatorWarmGraceTests {
    static let udid = "A1"
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private var device: SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: Self.udid) }
    private let a = UUID(), b = UUID(), stranger = UUID()

    /// `list` answers a one-device listing in `state`; every other call prints nothing.
    private struct ListingSimctl: SimctlRunning {
        let state: String
        func run(_ arguments: [String]) async throws -> Data {
            guard arguments.first == "list" else { return Data() }
            return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"udid":"A1","name":"iPhone 17 Pro","state":"\#(state)","isAvailable":true}]}}"#.utf8)
        }
    }

    /// Counts factory calls; always hands out the same worker.
    final class Factory: Sendable {
        let worker: StubWorker
        private let made = Mutex(0)
        init(_ worker: StubWorker) { self.worker = worker }
        func make() -> StubWorker { made.withLock { $0 += 1 }; return worker }
        var calls: Int { made.withLock { $0 } }
    }

    /// The worker's ops at each `onDetach` (pins what was sent before the lanes let go).
    final class OpsAtDetach: Sendable {
        private let log = Mutex<[[String]]>([])
        func record(_ ops: [String]) { log.withLock { $0.append(ops) } }
        var all: [[String]] { log.withLock { $0 } }
    }

    final class Detaches: Sendable {
        private let log = Mutex<[String]>([])
        func record(_ udid: String) { log.withLock { $0.append(udid) } }
        var all: [String] { log.withLock { $0 } }
    }

    private func make(_ factory: Factory, clock: ManualClock, grace: Duration = .seconds(45), state: String = "Booted",
                      detaches: Detaches = Detaches(), ringStopBudget: Duration = .seconds(2),
                      axReadBudget: Duration = SimulatorReadback.axBudget) async -> SimulatorService {
        let service = SimulatorService(simctl: ListingSimctl(state: state), workerFactory: { _ in factory.make() },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose,
                                       ringStopBudget: ringStopBudget, axReadBudget: axReadBudget,
                                       warmGrace: grace, graceClock: clock)
        await service.setOnDetach { detaches.record($0) }
        return service
    }

    private func ring(epoch: UInt32) throws -> FrameRingWriter {
        try FrameRingWriter(name: FrameRingWriter.makeName(pid: getpid()), width: 4, height: 2, bytesPerRow: 16,
                            orientationDegrees: 0, epoch: epoch, registry: RingRegistry())
    }

    private func reply(_ ring: FrameRingWriter) -> [String: String] {
        ["name": ring.name, "width": String(ring.width), "height": String(ring.height), "bytesPerRow": String(ring.bytesPerRow),
         "slots": "3", "orientationDegrees": "0", "epoch": String(ring.epoch)]
    }

    private func isLinked(_ name: String) -> Bool {
        guard let reader = try? FrameRing(name: name) else { return false }
        reader.close()
        return true
    }

    private func ops(_ worker: StubWorker) async -> [String] { await worker.requests.map(\.op) }

    private func code(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do { try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    /// A framebuffer worker attached by `a` and released: warm.
    private func warmed(_ first: FrameRingWriter, clock: ManualClock, detaches: Detaches = Detaches(),
                        state: String = "Booted") async throws -> (SimulatorService, Factory) {
        let worker = StubWorker(capabilities: ["framebuffer", "hid"])
        await worker.setReply("ringStart", result: reply(first))
        let factory = Factory(worker)
        let service = await make(factory, clock: clock, state: state, detaches: detaches)
        _ = try await service.attach(device, holder: a, wantsRing: true)
        try await service.release(device, holder: a)
        return (service, factory)
    }

    @Test func releasingTheLastHoldKeepsTheWorkerWarmWithItsRingStopped() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let clock = ManualClock()
        let detaches = Detaches()
        let (service, factory) = try await warmed(first, clock: clock, detaches: detaches)
        #expect(await factory.worker.stopped == false)
        #expect(await ops(factory.worker) == ["ringStart", "ringStop"])
        #expect(await service.ring(udid: Self.udid) == nil)
        #expect(!isLinked(first.name))
        #expect(await service.isWarm(udid: Self.udid))
        #expect(await service.isAttached(Self.udid) == false)
        #expect(await service.deviceStates().isEmpty)
        #expect(await service.workerStatus(udid: Self.udid) == nil)
        #expect(await service.refreshRingIfStale(udid: Self.udid, staleEpoch: 1) == nil)
        #expect(detaches.all == [Self.udid])
        // Nothing asked the worker for a ring while warm.
        #expect(await ops(factory.worker) == ["ringStart", "ringStop"])
    }

    @Test func aReattachWithinTheGraceReusesTheWorkerAndRestartsOnlyTheRing() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let second = try ring(epoch: 2)
        defer { second.close() }
        let clock = ManualClock()
        let (service, factory) = try await warmed(first, clock: clock)
        await clock.waitForSleepers(1)
        await factory.worker.setReply("ringStart", result: reply(second))
        let attached = try await service.attach(device, holder: b, wantsRing: true)
        #expect(factory.calls == 1)
        #expect(attached.ringName == second.name)
        #expect(await service.ring(udid: Self.udid)?.epoch == 2)
        #expect(await ops(factory.worker) == ["ringStart", "ringStop", "ringStart"])
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(await service.isAttached(Self.udid))
        #expect(await service.holders(udid: Self.udid) == [b])
        // The grace timer was cancelled: running the clock past it tears nothing down.
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(120))
        #expect(await factory.worker.stopped == false)
        #expect(await service.isAttached(Self.udid))
    }

    @Test func theGraceRunningOutTearsTheWarmWorkerDown() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let clock = ManualClock()
        let (service, factory) = try await warmed(first, clock: clock)
        await clock.waitForSleepers(1)
        let grace = try #require(await service.warmGraceTask(udid: Self.udid))
        clock.advance(by: .seconds(44))
        #expect(await service.isWarm(udid: Self.udid))
        clock.advance(by: .seconds(1))
        // Not a bare `.value`: past the time limit it never ends and holds the whole run open (#599).
        await untilCancelled(grace)
        #expect(await factory.worker.stopped)
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(await service.isAttached(Self.udid) == false)
        // A later attach spawns a new worker.
        _ = try await service.attach(device, holder: a, wantsRing: true)
        #expect(factory.calls == 2)
    }

    @Test func aWarmDeviceRefusesInputAndActionsFromAnyone() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let (service, factory) = try await warmed(first, clock: ManualClock())
        let before = await factory.worker.requests.count
        let touch = SimulatorInputParams(sessionID: session, udid: Self.udid, seq: 1,
                                         events: [SimulatorTouch(phase: .down, x: 0.5, y: 0.5, pointer: 0)])
        let home = SimulatorButtonParams(sessionID: session, udid: Self.udid, button: .home)
        for connection in [stranger, a] {
            #expect(await code { try await service.input(touch, connection: connection) } == .simulatorNotAttached)
            #expect(await code { try await service.button(home, connection: connection) } == .simulatorNotAttached)
            #expect(await code { _ = try await service.rotate(device, connection: connection) } == .simulatorNotAttached)
        }
        #expect(await code { try await service.button(home, connection: nil) } == .simulatorNotAttached)
        #expect(await factory.worker.requests.count == before)
    }

    @Test func aToolAttachOnAWarmWorkerReusesItWithoutARing() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let clock = ManualClock()
        let (service, factory) = try await warmed(first, clock: clock)
        await clock.waitForSleepers(1)
        let attached = try await service.attach(device, holder: b, wantsRing: false, startsRing: false)
        #expect(attached.width == 0)
        #expect(factory.calls == 1)
        #expect(await ops(factory.worker) == ["ringStart", "ringStop"])
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(await service.isAttached(Self.udid))
        #expect(await factory.worker.stopped == false)
        #expect(clock.sleeperCount == 0)
    }

    @Test func aPlainAttachOnAWarmWorkerReusesIt() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let (service, factory) = try await warmed(first, clock: ManualClock())
        try await service.attach(device)
        #expect(factory.calls == 1)
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(await service.isAttached(Self.udid))
    }

    @Test func theLastHoldersConnectionEndingGoesWarmAnEarlierOneKeepsItAttached() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let factory = Factory(worker)
        let service = await make(factory, clock: ManualClock())
        _ = try await service.attach(device, holder: a, wantsRing: false)
        _ = try await service.attach(device, holder: b, wantsRing: false)
        await service.connectionEnded(a)
        #expect(await service.isAttached(Self.udid))
        #expect(await service.isWarm(udid: Self.udid) == false)
        await service.connectionEnded(b)
        #expect(await service.isWarm(udid: Self.udid))
        #expect(await service.isAttached(Self.udid) == false)
        #expect(await worker.stopped == false)
    }

    @Test func shutdownOfAWarmDeviceTearsItDownAtOnce() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let clock = ManualClock()
        let (service, factory) = try await warmed(first, clock: clock)
        await clock.waitForSleepers(1)
        try await service.shutdown(device)
        #expect(await factory.worker.stopped)
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(clock.sleeperCount == 0)
    }

    @Test func eraseOfAWarmDeviceTearsItDownAtOnce() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let clock = ManualClock()
        let (service, factory) = try await warmed(first, clock: clock, state: "Shutdown")
        await clock.waitForSleepers(1)
        try await service.erase(device)
        #expect(await factory.worker.stopped)
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(clock.sleeperCount == 0)
    }

    @Test func detachOfAWarmDeviceTearsItDownAtOnce() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let clock = ManualClock()
        let (service, factory) = try await warmed(first, clock: clock)
        await clock.waitForSleepers(1)
        try await service.detach(device)
        #expect(await factory.worker.stopped)
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(clock.sleeperCount == 0)
    }

    @Test func shutdownAllStopsWarmWorkers() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let clock = ManualClock()
        let detaches = Detaches()
        let (service, factory) = try await warmed(first, clock: clock, detaches: detaches)
        await clock.waitForSleepers(1)
        await service.shutdownAll()
        #expect(await factory.worker.stopped)
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(clock.sleeperCount == 0)
    }

    @Test func aZeroGraceTearsDownAtOnce() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let factory = Factory(worker)
        let service = await make(factory, clock: ManualClock(), grace: .zero)
        _ = try await service.attach(device, holder: a, wantsRing: false)
        try await service.release(device, holder: a)
        #expect(await worker.stopped)
        #expect(await service.isWarm(udid: Self.udid) == false)
        _ = try await service.attach(device, holder: a, wantsRing: false)
        await service.connectionEnded(a)
        #expect(await service.isWarm(udid: Self.udid) == false)
        #expect(factory.calls == 2)
    }

    /// The grace running out while a re-attach is in its ringStart must not tear the re-attached worker down.
    @Test func theGraceFiringDuringAReattachTearsNothingDown() async throws {
        // No framebuffer at first: the first attach sends no ringStart, so the held one is the re-attach's.
        let worker = StubWorker(holdRingStart: true, capabilities: ["hid"])
        let ring = try ring(epoch: 1)
        defer { ring.close() }
        await worker.setReply("ringStart", result: reply(ring))
        let factory = Factory(worker)
        let clock = ManualClock()
        let service = await make(factory, clock: clock)
        _ = try await service.attach(device, holder: a, wantsRing: true)
        try await service.release(device, holder: a)
        await clock.waitForSleepers(1)
        let grace = try #require(await service.warmGraceTask(udid: Self.udid))
        await worker.setCapabilities(["hid", "framebuffer"])
        let device = device, b = b
        let reattach = Task { try await service.attach(device, holder: b, wantsRing: true) }
        await worker.waitUntilRingStartHeld()
        clock.advance(by: .seconds(60))
        await grace.value
        await worker.releaseRingStart()
        let attached = try await reattach.value
        #expect(attached.ringName == ring.name)
        #expect(await worker.stopped == false)
        #expect(await service.isAttached(Self.udid))
        #expect(factory.calls == 1)
    }

    @Test func enteringWarmDetachesTheLanesBeforeTheRingStop() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let worker = StubWorker(capabilities: ["framebuffer"])
        await worker.setReply("ringStart", result: reply(first))
        let service = await make(Factory(worker), clock: ManualClock())
        let seen = OpsAtDetach()
        await service.setOnDetach { _ in seen.record(await worker.requests.map(\.op)) }
        _ = try await service.attach(device, holder: a, wantsRing: true)
        try await service.release(device, holder: a)
        #expect(seen.all == [["ringStart"]])
        #expect(await ops(worker) == ["ringStart", "ringStop"])
    }

    /// The `axStatus` outstanding when the device goes warm is never cancelled: it lands, and the warm re-attach (which
    /// reads no AX again: settings are known) shows it.
    @Test func anAXReadOutstandingWhenTheDeviceGoesWarmLandsForTheReattach() async throws {
        let worker = StubWorker(capabilities: ["hid", "axSettings"], hangOps: ["axStatus"])
        await worker.setReply("axStatus", result: ["reduceMotion": "on"])
        let service = await make(Factory(worker), clock: ManualClock(), axReadBudget: .zero)
        _ = try await service.attach(device, holder: a, wantsRing: false)
        #expect(await service.isReadingAX(udid: Self.udid))
        try await service.release(device, holder: a)
        #expect(await service.isReadingAX(udid: Self.udid))
        await worker.unhang("axStatus")
        #expect(await pollUntil { await !service.isReadingAX(udid: Self.udid) })
        _ = try await service.attach(device, holder: b, wantsRing: false)
        #expect(await service.deviceStates().first?.settings.reduceMotion == "on")
        #expect(await worker.cancelledOps.isEmpty)
        #expect(await worker.requests.filter { $0.op == "axStatus" }.count == 1)
    }

    /// Two attaches racing a warm device's (held) ringStop: neither sends ringStart before the ringStop finished.
    @Test func concurrentReattachesWaitForTheWarmRingStop() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let worker = StubWorker(capabilities: ["framebuffer"], hangOps: ["ringStop"])
        await worker.setReply("ringStart", result: reply(first))
        let factory = Factory(worker)
        let service = await make(factory, clock: ManualClock(), ringStopBudget: .seconds(60))
        _ = try await service.attach(device, holder: a, wantsRing: true)
        let device = device, a = a, b = b, stranger = stranger
        let release = Task { try await service.release(device, holder: a) }
        #expect(await pollUntil { await worker.requests.map(\.op) == ["ringStart", "ringStop"] })
        let one = Task { try await service.attach(device, holder: b, wantsRing: true) }
        let two = Task { try await service.attach(device, holder: stranger, wantsRing: true) }
        // Give a wrong (early) ringStart time to go out.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await ops(worker) == ["ringStart", "ringStop"])
        await worker.unhang("ringStop")
        try await release.value
        #expect(try await one.value.ringName == first.name)
        #expect(try await two.value.ringName == first.name)
        #expect(await ops(worker) == ["ringStart", "ringStop", "ringStart", "ringStart"])
        #expect(factory.calls == 1)
        #expect(await service.isAttached(Self.udid))
        #expect(await service.holders(udid: Self.udid) == [b, stranger])
    }

    @Test func aConnectionWithoutHoldsEndingLeavesAWarmDeviceWarm() async throws {
        let first = try ring(epoch: 1)
        defer { first.close() }
        let clock = ManualClock()
        let (service, factory) = try await warmed(first, clock: clock)
        await clock.waitForSleepers(1)
        let grace = try #require(await service.warmGraceTask(udid: Self.udid))
        await service.connectionEnded(stranger)
        await service.connectionEnded(a)
        #expect(await service.isWarm(udid: Self.udid))
        #expect(await service.warmGraceTask(udid: Self.udid) == grace)
        #expect(clock.sleeperCount == 1)
        #expect(await factory.worker.stopped == false)
    }
}
