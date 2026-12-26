import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorStateHubTests {
    static let host = HostID(rawValue: "h")
    static let a = SessionID(host: host, local: "a"), b = SessionID(host: host, local: "b")
    static let phone = SimulatorDevice(udid: "U1", name: "iPhone", runtime: "iOS 27.0", state: .shutdown, isAvailable: true)

    final class Source: Sendable {
        let value = Mutex<(devices: [SimulatorDevice]?, attached: [SimulatorDeviceState])>(([phone], []))
        let reads = Mutex(0)
        var read: SimulatorStateHub.Read {
            { self.reads.withLock { $0 += 1 }; return self.value.withLock { $0 } }
        }
    }

    static var booted: SimulatorDevice { var device = phone; device.state = .booted; return device }

    @Test func subscribeAnswersTheCurrentStateAndANudgePushesOnlyChanges() async {
        let source = Source()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let sub = await hub.subscribe(Self.a)
        #expect(sub.state == SimulatorState(sessionID: Self.a, devices: [Self.phone], attached: []))
        await hub.nudge()                                  // unchanged: nothing pushed
        source.value.withLock { $0.devices = [Self.booted] }
        await hub.nudge()
        var events = sub.events.makeAsyncIterator()
        #expect(await events.next()?.devices == [Self.booted])
        await hub.unsubscribe(sub.id)
        #expect(await hub.isPolling == false)
        await hub.stop()
    }

    /// #1612: an attached device a run holds says whether it is muted, whatever the udid's case.
    @Test func anAttachedDeviceCarriesItsSound() async {
        let source = Source()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let sounds = Mutex<[String: SimulatorSound]>([:])
        await hub.setSounds { sounds.withLock { $0 } }
        source.value.withLock { $0.attached = [SimulatorDeviceState(udid: "u1", status: .running), SimulatorDeviceState(udid: "U2", status: .running)] }
        let sub = await hub.subscribe(Self.a)
        #expect(sub.state.attached.map(\.sound) == [nil, nil])
        sounds.withLock { $0 = ["U1": .muted] }
        await hub.nudge()
        var events = sub.events.makeAsyncIterator()
        #expect(await events.next()?.attached.map(\.sound) == [.muted, nil])
        await hub.stop()
    }

    @Test func eachSessionGetsItsOwnIDAndAFailedListKeepsTheLastDevices() async {
        let source = Source()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let first = await hub.subscribe(Self.a)
        let second = await hub.subscribe(Self.b)
        #expect(first.state.sessionID == Self.a)
        #expect(second.state.sessionID == Self.b)
        source.value.withLock { $0 = (nil, [SimulatorDeviceState(udid: "U1", status: .fused)]) }
        await hub.nudge()
        var events = first.events.makeAsyncIterator()
        let pushed = await events.next()
        #expect(pushed?.devices == [Self.phone])
        #expect(pushed?.attached.first?.status == .fused)
        var others = second.events.makeAsyncIterator()
        #expect(await others.next()?.sessionID == Self.b)
        await hub.stop()
    }

    @Test func pollingRunsOnlyWhileSubscribedAndPicksUpOutsideChanges() async {
        let clock = ManualClock()
        let source = Source()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(2), clock: clock)
        #expect(await hub.isPolling == false)
        let sub = await hub.subscribe(Self.a)
        #expect(await hub.isPolling)
        source.value.withLock { $0.devices = [Self.booted] }   // booted from Xcode: no nudge
        await clock.waitForSleepers()
        clock.advance(by: .seconds(2))
        var events = sub.events.makeAsyncIterator()
        #expect(await events.next()?.devices == [Self.booted])
        await hub.unsubscribe(sub.id)
        #expect(await hub.isPolling == false)
        #expect(await hub.subscriberCount == 0)
    }

    /// Without subscribers neither a nudge nor the clock reads anything (no `simctl list` nobody asked for).
    @Test func nothingIsReadWithoutSubscribers() async {
        let clock = ManualClock()
        let source = Source()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(2), clock: clock)
        await hub.nudge()
        #expect(source.reads.withLock { $0 } == 0)
        let sub = await hub.subscribe(Self.a)
        await hub.unsubscribe(sub.id)
        let after = source.reads.withLock { $0 }
        await hub.nudge()
        clock.advance(by: .seconds(10))
        #expect(clock.sleeperCount == 0)
        #expect(source.reads.withLock { $0 } == after)
    }

    @Test func aSlowConsumerGetsOnlyTheNewestState() async {
        let source = Source()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let sub = await hub.subscribe(Self.a)
        for status in [SimulatorWorkerStatus.running, .restarting, .fused] {
            source.value.withLock { $0.attached = [SimulatorDeviceState(udid: "U1", status: status)] }
            await hub.nudge()
        }
        var events = sub.events.makeAsyncIterator()
        #expect(await events.next()?.attached.first?.status == .fused)
        await hub.stop()
    }

    /// A read (`simctl list`) parks while `gated`; counts reads and the most running at once.
    final class GatedSource: Sendable {
        private struct State {
            var gated = false
            var parked: [CheckedContinuation<Void, Never>] = []
            var active = 0
            var maxActive = 0
            var reads = 0
        }
        private let state = Mutex(State())
        var reads: Int { state.withLock { $0.reads } }
        var maxActive: Int { state.withLock { $0.maxActive } }
        var parkedCount: Int { state.withLock { $0.parked.count } }
        func arm() { state.withLock { $0.gated = true } }
        /// Lets the parked reads finish; later reads still park.
        func releaseParked() {
            let parked = state.withLock { state in
                defer { state.parked.removeAll() }
                return state.parked
            }
            parked.forEach { $0.resume() }
        }
        func open() {
            let parked = state.withLock { state in
                state.gated = false
                defer { state.parked.removeAll() }
                return state.parked
            }
            parked.forEach { $0.resume() }
        }
        var read: SimulatorStateHub.Read {
            { [self] in
                let gated = state.withLock { state in
                    state.reads += 1
                    state.active += 1
                    state.maxActive = max(state.maxActive, state.active)
                    return state.gated
                }
                if gated {
                    await withCheckedContinuation { continuation in
                        let resumeNow = state.withLock { state in
                            guard state.gated else { return true }
                            state.parked.append(continuation)
                            return false
                        }
                        if resumeNow { continuation.resume() }
                    }
                }
                state.withLock { $0.active -= 1 }
                return ([SimulatorStateHubTests.phone], [])
            }
        }
    }

    /// A burst of nudges while a read runs: no second read runs concurrently, and the burst costs one follow-up read.
    @Test func aBurstOfNudgesRunsOneReadPlusOneFollowUp() async {
        let source = GatedSource()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let sub = await hub.subscribe(Self.a)
        #expect(source.reads == 1)
        source.arm()
        let first = Task { await hub.nudge() }
        #expect(await pollUntil { source.parkedCount == 1 })
        let burst = (0..<5).map { _ in Task { await hub.nudge() } }
        #expect(await pollUntil { await hub.joinedLoads == 5 })
        #expect(source.reads == 2, "the burst only marked the running read dirty")
        source.open()
        await first.value
        for nudge in burst { await nudge.value }
        #expect(source.reads == 3, "one follow-up for the whole burst")
        #expect(source.maxActive == 1)
        await hub.unsubscribe(sub.id)
        await hub.stop()
    }

    @Test func stopEndsEveryStream() async {
        let hub = SimulatorStateHub(read: Source().read, interval: .seconds(3600), clock: ManualClock())
        let sub = await hub.subscribe(Self.a)
        await hub.stop()
        var events = sub.events.makeAsyncIterator()
        #expect(await events.next() == nil)
        #expect(await hub.isPolling == false)
        let late = await hub.subscribe(Self.b)
        var lateEvents = late.events.makeAsyncIterator()
        #expect(await lateEvents.next() == nil)
        #expect(await hub.subscriberCount == 0)
    }

    @Test func anExternalPoseEventPushesTheNewPoseToSubscribers() async throws {
        let udid = "6F1D2B3A-0000-4000-8000-000000000001"
        let worker = StubWorker(capabilities: ["hid", "rotation", "fold"])
        await worker.setReply("foldStatus", result: ["angle": "180.000", "screen": "inner", "degrees": "90"])
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        let hub = SimulatorStateHub(read: { (devices: nil, attached: await service.deviceStates()) },
                                    interval: .seconds(3600), clock: ManualClock())
        await service.setOnChange { Task { await hub.nudge() } }       // as `Daemon` wires it
        _ = try await service.attach(SimulatorDeviceParams(sessionID: Self.a, udid: udid), holder: UUID(), wantsRing: false)
        let sub = await hub.subscribe(Self.a)
        #expect(sub.state.attached.first?.hinge == 180)
        await worker.emit(SimWorkerEvent(event: "pose", degrees: 0, screen: "cover", angle: 0))
        var events = sub.events.makeAsyncIterator()
        let pushed = await events.next()
        #expect(pushed?.attached.first?.hinge == 0)
        #expect(pushed?.attached.first?.orientationDegrees == 0)
        await hub.stop()
        await service.shutdownAll()
    }
}

/// #1477: a hung `simctl list` (CoreSimulator wedged, every read hitting the runner's deadline) never holds a subscribe.
extension SimulatorStateHubTests {
    @Test func aLaterSubscribeAnswersAtOnceWhileAReadHangs() async {
        let source = GatedSource()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let first = await hub.subscribe(Self.a)
        source.arm()
        let nudge = Task { await hub.nudge() }
        #expect(await pollUntil { source.parkedCount == 1 })
        let second = await hub.subscribe(Self.b)
        #expect(second.state == SimulatorState(sessionID: Self.b, devices: [Self.phone], attached: []))
        #expect(source.parkedCount == 1, "answered while the read stayed parked")
        source.open()
        await nudge.value
        await hub.unsubscribe(first.id)
        await hub.unsubscribe(second.id)
        await hub.stop()
    }

    /// The poll keeps asking for reads while each one is slow: a caller waits for its own read, never for the pass.
    @Test func aWaiterReturnsAfterItsReadWhileThePassGoesOn() async {
        let source = GatedSource()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let sub = await hub.subscribe(Self.a)
        source.arm()
        let first = Task { await hub.nudge() }
        #expect(await pollUntil { source.parkedCount == 1 })
        let second = Task { await hub.nudge() }
        #expect(await pollUntil { await hub.joinedLoads == 1 })
        source.releaseParked()
        await first.value
        #expect(await pollUntil { source.parkedCount == 1 }, "the follow-up read runs for the second caller")
        let third = Task { await hub.nudge() }
        #expect(await pollUntil { await hub.joinedLoads == 2 })
        source.releaseParked()
        await second.value
        source.open()
        await third.value
        #expect(source.maxActive == 1)
        await hub.unsubscribe(sub.id)
        await hub.stop()
    }

    @Test func aFailedListReportsAProblemUntilAListSucceeds() async {
        let source = Source()
        source.value.withLock { $0.devices = nil }
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let sub = await hub.subscribe(Self.a)
        #expect(sub.state.devices.isEmpty)
        #expect(sub.state.listProblem == SimulatorStateHub.listProblem)
        source.value.withLock { $0.devices = [Self.phone] }
        await hub.nudge()
        var events = sub.events.makeAsyncIterator()
        let pushed = await events.next()
        #expect(pushed?.devices == [Self.phone])
        #expect(pushed?.listProblem == nil)
        await hub.stop()
    }

    @Test func stopReleasesACallerWaitingForARead() async {
        let source = GatedSource()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let sub = await hub.subscribe(Self.a)
        source.arm()
        let first = Task { await hub.nudge() }
        #expect(await pollUntil { source.parkedCount == 1 })
        let waiting = Task { await hub.nudge() }
        #expect(await pollUntil { await hub.joinedLoads == 1 })
        await hub.stop()
        await waiting.value
        source.open()
        await first.value
        _ = sub
    }
}

/// #1477 review: subscribes with nothing fresh to answer join one read, wait a bounded time, and never answer an idle
/// cache.
extension SimulatorStateHubTests {
    @Test func subscribesBeforeTheFirstReadLandsShareIt() async {
        let source = GatedSource()
        source.arm()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let first = Task { await hub.subscribe(Self.a) }
        #expect(await pollUntil { source.parkedCount == 1 })
        let second = Task { await hub.subscribe(Self.b) }
        #expect(await staysFalse(for: .milliseconds(50)) { source.reads > 1 })
        source.open()
        #expect(await first.value.state.devices == [Self.phone])
        #expect(await second.value.state.devices == [Self.phone])
        #expect(source.reads == 1, "the second subscribe joined the running read")
        await hub.stop()
    }

    @Test func aSubscribeWaitsForAHungReadOnlyUpToItsLimit() async {
        let source = GatedSource()
        source.arm()
        let waitClock = ManualClock()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock(),
                                    waitLimit: .seconds(3), waitClock: waitClock)
        let pending = Task { await hub.subscribe(Self.a) }
        #expect(await pollUntil { source.parkedCount == 1 })
        await waitClock.waitForSleepers()
        waitClock.advance(by: .seconds(3))
        let sub = await pending.value
        #expect(sub.state.devices.isEmpty)
        #expect(sub.state.listProblem == SimulatorStateHub.listProblem)
        source.open()
        var events = sub.events.makeAsyncIterator()
        let pushed = await events.next()
        #expect(pushed?.devices == [Self.phone])
        #expect(pushed?.listProblem == nil)
        await hub.stop()
    }

    @Test func aSubscribeAfterAnIdleStretchReadsAgain() async {
        let source = Source()
        let hub = SimulatorStateHub(read: source.read, interval: .seconds(3600), clock: ManualClock())
        let first = await hub.subscribe(Self.a)
        await hub.unsubscribe(first.id)
        source.value.withLock { $0.devices = [Self.booted] }   // changed while nobody polled
        let second = await hub.subscribe(Self.b)
        #expect(second.state.devices == [Self.booted])
        #expect(second.state.listProblem == nil)
        await hub.stop()
    }
}
