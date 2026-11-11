import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Answers simctl calls by argument list; unrouted calls fail like a non-zero exit.
final class RoutingSimctl: SimctlRunning, Sendable {
    private let routes = Mutex<[[String]: Result<Data, SimctlError>]>([:])
    private let log = Mutex<[[String]]>([])
    func on(_ args: [String], _ output: String) { routes.withLock { $0[args] = .success(Data(output.utf8)) } }
    func fail(_ args: [String]) { routes.withLock { $0[args] = .failure(.failed(status: 1, message: "nope")) } }
    var calls: [[String]] { log.withLock { $0 } }
    func run(_ arguments: [String]) async throws -> Data {
        log.withLock { $0.append(arguments) }
        guard let route = routes.withLock({ $0[arguments] }) else { throw SimctlError.failed(status: 2, message: "unrouted") }
        return try route.get()
    }
}

/// Parks one simctl call until opened (`waitParked` returns once it is parked).
private actor SimctlParkGate {
    private var parked: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?
    private var isParked = false
    func park() async {
        isParked = true
        waiter?.resume()
        waiter = nil
        await withCheckedContinuation { parked = $0 }
    }
    func waitParked() async {
        if isParked { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter = $0 }
        } onCancel: {
            Task { await self.wakeWaiter() }
        }
    }
    /// The cancelled `waitParked` returns (#496); the park itself stays shut.
    private func wakeWaiter() {
        waiter?.resume()
        waiter = nil
    }
    func open() {
        parked?.resume()
        parked = nil
    }
}

/// Calls whose argv contains `parkOn`: the `parkCall`-th (1-based) parks on `gate` then answers `parked`, the others
/// answer `other`. Every other call fails like an unrouted one.
private final class ParkingSimctl: SimctlRunning, Sendable {
    let gate = SimctlParkGate()
    private let count = Mutex(0)
    private let parkCall: Int, parked: String, other: String, parkOn: String
    init(parkCall: Int, parked: String, other: String, parkOn: String = "appearance") {
        self.parkCall = parkCall; self.parked = parked; self.other = other; self.parkOn = parkOn
    }
    func run(_ arguments: [String]) async throws -> Data {
        guard arguments.contains(parkOn) else { throw SimctlError.failed(status: 2, message: "unrouted") }
        let call = count.withLock { $0 += 1; return $0 }
        guard call == parkCall else { return Data(other.utf8) }
        await gate.park()
        return Data(parked.utf8)
    }
}

@Suite(.timeLimit(.minutes(1))) struct SimulatorReadbackTests {
    static let udid = "6F1D2B3A-0000-4000-8000-000000000001"
    static let device = SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: udid)

    /// Zero warm grace: a release forgets the read-back at once (a warm worker keeps it: `SimulatorWarmGraceTests`).
    private func service(_ simctl: RoutingSimctl, _ worker: StubWorker) -> SimulatorService {
        SimulatorService(simctl: simctl, workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                         validator: SimulatorProvider.validateLoose, warmGrace: .zero)
    }

    @Test func simctlAndTheAXHelperFillTheValues() async {
        let simctl = RoutingSimctl()
        simctl.on(["ui", Self.udid, "appearance"], "dark\n")
        simctl.on(["ui", Self.udid, "content_size"], "extra-large\n")
        simctl.on(["ui", Self.udid, "increase_contrast"], "enabled\n")
        let worker = StubWorker(capabilities: ["axSettings"])
        await worker.setReply("axStatus", result: ["reduceMotion": "on", "reduceTransparency": "off", "buttonShapes": "off",
                                                    "voiceOver": "off", "colorFilter": "grayscale"])
        let values = await SimulatorReadback.read(udid: Self.udid, simctl: simctl, worker: worker, axSettings: true)
        #expect(values == SimulatorSettingValues(appearance: "dark", contentSize: "extra-large", increaseContrast: "on",
                                                 reduceMotion: "on", reduceTransparency: "off", buttonShapes: "off", voiceOver: "off",
                                                 colorFilter: "grayscale"))
        #expect(await worker.requests.map(\.op) == ["axStatus"])
    }

    @Test func failuresLeaveTheirFieldsNilAndNoAXCallWithoutTheCapability() async {
        let simctl = RoutingSimctl()
        simctl.on(["ui", Self.udid, "appearance"], "light")
        simctl.fail(["ui", Self.udid, "content_size"])
        let worker = StubWorker()
        let values = await SimulatorReadback.read(udid: Self.udid, simctl: simctl, worker: worker, axSettings: false)
        #expect(values.appearance == "light")
        #expect(values.contentSize == nil)
        #expect(values.increaseContrast == nil)
        #expect(values.reduceMotion == nil)
        #expect(await worker.requests.isEmpty)
    }

    @Test func garbageOutputIsNotAValue() async {
        let simctl = RoutingSimctl()
        simctl.on(["ui", Self.udid, "appearance"], "")
        simctl.on(["ui", Self.udid, "content_size"], "--rm -rf\n")
        simctl.on(["ui", Self.udid, "increase_contrast"], "maybe\n")
        let worker = StubWorker(capabilities: ["axSettings"])
        await worker.setReply("axStatus", result: ["reduceMotion": "sideways", "colorFilter": "sepia"])
        let values = await SimulatorReadback.read(udid: Self.udid, simctl: simctl, worker: worker, axSettings: true)
        #expect(values == SimulatorSettingValues())
    }

    /// simctl's documented sentinels (`simctl help ui`) and look-alikes are not values: `unknown`/`unsupported` pass a
    /// letters-only rule, so content size takes only the 12 documented categories.
    @Test(arguments: ["unknown\n", "unsupported\n", "Large\n", "large-ish\n", "large extra\n", "large\t-\n", "\u{0}large\n"])
    func sentinelsAndLookAlikesAreNotAContentSize(output: String) async {
        let simctl = RoutingSimctl()
        simctl.on(["ui", Self.udid, "content_size"], output)
        simctl.on(["ui", Self.udid, "appearance"], "unsupported\n")
        simctl.on(["ui", Self.udid, "increase_contrast"], "unknown\n")
        let values = await SimulatorReadback.read(udid: Self.udid, simctl: simctl, worker: nil, axSettings: false)
        #expect(values == SimulatorSettingValues())
    }

    @Test func onlyTheFirstLineCountsAndCRLFIsTrimmed() async {
        let simctl = RoutingSimctl()
        simctl.on(["ui", Self.udid, "appearance"], "light\r\ndark\n")
        simctl.on(["ui", Self.udid, "content_size"], "\n\naccessibility-extra-extra-extra-large\n")
        simctl.on(["ui", Self.udid, "increase_contrast"], "disabled")
        let values = await SimulatorReadback.read(udid: Self.udid, simctl: simctl, worker: nil, axSettings: true)
        #expect(values == SimulatorSettingValues(appearance: "light", contentSize: "accessibility-extra-extra-extra-large",
                                                 increaseContrast: "off"))
    }

    @Test func firstLineRefusesNonUTF8AndHugeOutput() {
        #expect(SimulatorReadback.firstLine(Data([0xFF, 0xFE, 0x0A])) == nil)
        #expect(SimulatorReadback.firstLine(Data(String(repeating: "a", count: 10_000).utf8)) == nil)
        #expect(SimulatorReadback.firstLine(Data("  dark  \nx".utf8)) == "dark")
        #expect(SimulatorReadback.firstLine(Data()) == nil)
    }

    @Test func aWorkerThatFailsOrIsFusedDuringTheReadLeavesOnlyTheAXFieldsNil() async {
        let simctl = RoutingSimctl()
        simctl.on(["ui", Self.udid, "appearance"], "dark\n")
        let fused = StubWorker(capabilities: ["axSettings"])
        await fused.setThrowing("axStatus", error: ProtocolError(code: .workerFuse, message: "stopped after repeated crashes"))
        var values = await SimulatorReadback.read(udid: Self.udid, simctl: simctl, worker: fused, axSettings: true)
        #expect(values == SimulatorSettingValues(appearance: "dark"))
        let refusing = StubWorker(capabilities: ["axSettings"])
        await refusing.setReply("axStatus", ok: false, message: "helper missing", result: ["reduceMotion": "on"])
        values = await SimulatorReadback.read(udid: Self.udid, simctl: simctl, worker: refusing, axSettings: true)
        #expect(values == SimulatorSettingValues(appearance: "dark"))
    }

    @Test func attachAndControlsReadBackRecordTheLocationAndReportChanges() async throws {
        let simctl = RoutingSimctl()
        simctl.on(["ui", Self.udid, "appearance"], "light")
        simctl.on(["ui", Self.udid, "appearance", "dark"], "")
        simctl.on(["location", Self.udid, "set", "1.500000,2.000000"], "")
        let worker = StubWorker(capabilities: ["hid"])
        await worker.setReasons(["axSettings": "Needs the Xcode iOS Simulator SDK"])
        let service = service(simctl, worker)
        let changes = Mutex(0)
        await service.setOnChange { changes.withLock { $0 += 1 } }
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        var state = try #require(await service.deviceStates().first)
        #expect(state.settings.appearance == "light")
        #expect(state.capabilities == ["hid"])
        #expect(state.axReason == "Needs the Xcode iOS Simulator SDK")
        #expect(state.status == .running)
        simctl.on(["ui", Self.udid, "appearance"], "dark")
        try await service.control(SimulatorControlParams(sessionID: Self.device.sessionID, udid: Self.udid, setting: .appearance, value: "dark"))
        try await service.control(SimulatorControlParams(sessionID: Self.device.sessionID, udid: Self.udid, setting: .locationSet, value: "1.5,2"))
        state = try #require(await service.deviceStates().first)
        #expect(state.settings.appearance == "dark")
        #expect(state.settings.location == "1.500000,2.000000")
        #expect(changes.withLock { $0 } == 3)
        #expect(await worker.requests.contains { $0.op == "axStatus" } == false)
    }

    @Test func locationIsForgottenOnClearDetachAndErase() async throws {
        let simctl = RoutingSimctl()
        simctl.on(["location", Self.udid, "set", "1.000000,2.000000"], "")
        simctl.on(["location", Self.udid, "clear"], "")
        let worker = StubWorker()
        let service = service(simctl, worker)
        let holder = UUID()
        _ = try await service.attach(Self.device, holder: holder, wantsRing: false)
        let set = SimulatorControlParams(sessionID: Self.device.sessionID, udid: Self.udid, setting: .locationSet, value: "1,2")
        try await service.control(set)
        #expect(await service.deviceStates().first?.settings.location == "1.000000,2.000000")
        try await service.control(SimulatorControlParams(sessionID: Self.device.sessionID, udid: Self.udid, setting: .locationClear, value: ""))
        #expect(await service.deviceStates().first?.settings.location == nil)
        try await service.control(set)
        try await service.release(Self.device, holder: holder)
        #expect(await service.deviceStates().isEmpty)
        _ = try await service.attach(Self.device, holder: holder, wantsRing: false)
        #expect(await service.deviceStates().first?.settings.location == nil)
    }

    @Test func aFailedControlRecordsNothingAndReportsNoChange() async throws {
        let simctl = RoutingSimctl()
        simctl.fail(["location", Self.udid, "set", "1.000000,2.000000"])
        let service = service(simctl, StubWorker())
        let changes = Mutex(0)
        await service.setOnChange { changes.withLock { $0 += 1 } }
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        await #expect(throws: ProtocolError.self) {
            try await service.control(SimulatorControlParams(sessionID: Self.device.sessionID, udid: Self.udid, setting: .locationSet, value: "1,2"))
        }
        #expect(await service.deviceStates().first?.settings.location == nil)
        #expect(changes.withLock { $0 } == 1)
    }

    @Test func deviceStatesListAttachedUdidsSortedWithStatusAndOrientation() async throws {
        let simctl = RoutingSimctl()
        let workers = [StubWorker(capabilities: ["rotation", "hid"]), StubWorker()]
        let next = Mutex(0)
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in workers[next.withLock { defer { $0 += 1 }; return $0 }] },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        await workers[0].setReply("rotate", result: ["degrees": "90"])
        await workers[1].setStatus(.fused)
        let second = SimulatorDeviceParams(sessionID: Self.device.sessionID, udid: "B2")
        let first = SimulatorDeviceParams(sessionID: Self.device.sessionID, udid: "A1")
        _ = try await service.attach(second, holder: UUID(), wantsRing: false)
        _ = try await service.attach(first, holder: UUID(), wantsRing: false)
        // workers[0] serves "B2" (first factory call).
        _ = try await service.rotate(second, connection: nil)
        let states = await service.deviceStates()
        try #require(states.map(\.udid) == ["A1", "B2"])
        #expect(states[0].status == .fused)
        #expect(states[0].axReason == nil)
        #expect(states[1].capabilities == ["hid", "rotation"])
        #expect(states[1].orientationDegrees == 90)
    }

    @Test func theChangeHookRunsForEveryStateChangingCall() async throws {
        let simctl = RoutingSimctl()
        simctl.on(["list", "devices", "-j"], String(decoding: SimulatorActionTests.listing(state: "Shutdown"), as: UTF8.self))
        simctl.on(["boot", Self.udid], "")
        simctl.on(["shutdown", Self.udid], "")
        simctl.on(["erase", Self.udid], "")
        let worker = StubWorker()
        let service = service(simctl, worker)
        let changes = Mutex(0)
        await service.setOnChange { changes.withLock { $0 += 1 } }
        let one = UUID(), two = UUID()
        _ = try await service.attach(Self.device, holder: one, wantsRing: false)
        _ = try await service.attach(Self.device, holder: two, wantsRing: false)
        try await service.button(SimulatorButtonParams(sessionID: Self.device.sessionID, udid: Self.udid, button: .home), connection: nil)
        _ = try await service.rotate(Self.device, connection: nil)
        try await service.recover(Self.device, connection: nil)
        try await service.release(Self.device, holder: one)
        try await service.release(Self.device, holder: two)
        #expect(changes.withLock { $0 } == 7)
        try await service.detach(Self.device)
        #expect(changes.withLock { $0 } == 8)
        // Each fires once (shutdown and erase detach internally without a second report).
        try await service.boot(Self.device)
        try await service.shutdown(Self.device)
        try await service.erase(Self.device)
        #expect(changes.withLock { $0 } == 11)
        // A refused call reports nothing.
        await #expect(throws: ProtocolError.self) {
            try await service.button(SimulatorButtonParams(sessionID: Self.device.sessionID, udid: Self.udid, button: .home), connection: nil)
        }
        #expect(changes.withLock { $0 } == 11)
    }

    /// The AX helper Retry: a re-hello that now advertises `axSettings` makes the accessibility values readable.
    @Test func recoverReadsTheAccessibilityValuesOnceTheHelperIsAvailable() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        await worker.setReasons(["axSettings": "Needs the Xcode iOS Simulator SDK"])
        await worker.setReply("axStatus", result: ["voiceOver": "off", "colorFilter": "none"])
        let service = service(RoutingSimctl(), worker)
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        #expect(await service.deviceStates().first?.settings.voiceOver == nil)
        await worker.setCapabilities(["hid", "axSettings"])
        await worker.setReasons([:])
        try await service.recover(Self.device, connection: nil)
        let state = try #require(await service.deviceStates().first)
        #expect(state.settings == SimulatorSettingValues(voiceOver: "off", colorFilter: "none"))
        #expect(state.axReason == nil)
    }

    /// A worker whose `axStatus` outlasts the read budget (cold helper compile) never holds the attach up, and the
    /// request is never cancelled (a cancelled send leaves the serial worker busy with nothing pending in front of the
    /// next request, which would then time out as a wedge) nor duplicated: extra holders and a recover join it. Its late
    /// landing fills the values and pushes a change.
    @Test func aSlowAXStatusIsBoundedNeverCancelledNorDuplicatedAndPushesWhenItLands() async throws {
        let worker = StubWorker(capabilities: ["axSettings"], hangOps: ["axStatus"])
        await worker.setReply("axStatus", result: ["voiceOver": "on"])
        let service = SimulatorService(simctl: RoutingSimctl(), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose, axReadBudget: .milliseconds(30))
        let changes = Mutex(0)
        await service.setOnChange { changes.withLock { $0 += 1 } }
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        #expect(await service.deviceStates().first?.settings == SimulatorSettingValues())
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        try await service.recover(Self.device, connection: nil)
        #expect(await worker.requests.filter { $0.op == "axStatus" }.count == 1)
        #expect(await worker.cancelledOps.isEmpty)
        #expect(await service.isReadingAX(udid: Self.udid))
        #expect(changes.withLock { $0 } == 3)
        await worker.unhang("axStatus")
        var waited = 0
        while await service.isReadingAX(udid: Self.udid), waited < 400 {
            try await Task.sleep(for: .milliseconds(5))
            waited += 1
        }
        #expect(await service.deviceStates().first?.settings.voiceOver == "on")
        #expect(changes.withLock { $0 } == 4)
    }

    /// Through the real client: the budget-expired `axStatus` stays pending (not cancelled), so a request queued
    /// behind it is not a wedge signal.
    @Test func aBudgetExpiredAXStatusStaysPendingOnTheRealClient() async throws {
        let fake = try FakeSimWorker(capabilities: ["axSettings"], hangOnOps: ["axStatus"])
        let client = SimWorkerClient(executable: fake.executable, udid: Self.udid)
        let service = SimulatorService(simctl: RoutingSimctl(), workerFactory: { _ in client }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose, axReadBudget: .milliseconds(50))
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        #expect(await client.pendingCount == 1)
        #expect(await client.timeoutCount == 1)
        try await service.detach(Self.device)
        #expect(await client.pendingCount == 0)
    }

    /// The helper can read a stale preference right after a set: the set value is shown over the read-back, and a
    /// delayed re-read runs (and pushes) once.
    @Test func anAXControlOverlaysTheSetValueOverAStaleReadAndReReadsOnce() async throws {
        let worker = StubWorker(capabilities: ["axSettings"])
        await worker.setReply("axStatus", result: ["reduceMotion": "off"])
        let service = SimulatorService(simctl: RoutingSimctl(), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose, axRecheckDelay: .milliseconds(20))
        let changes = Mutex(0)
        await service.setOnChange { changes.withLock { $0 += 1 } }
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        let set = SimulatorControlParams(sessionID: Self.device.sessionID, udid: Self.udid, setting: .reduceMotion, value: "on")
        try await service.control(set)
        #expect(await service.deviceStates().first?.settings.reduceMotion == "on")
        await service.awaitAXRecheck(udid: Self.udid)
        #expect(await service.deviceStates().first?.settings.reduceMotion == "on")
        #expect(await worker.requests.filter { $0.op == "axStatus" }.count == 3)
        #expect(changes.withLock { $0 } == 3)
        // A read that agrees ends the overlay: a later stale read shows through.
        await worker.setReply("axStatus", result: ["reduceMotion": "on"])
        try await service.recover(Self.device, connection: nil)
        await worker.setReply("axStatus", result: ["reduceMotion": "off"])
        try await service.recover(Self.device, connection: nil)
        #expect(await service.deviceStates().first?.settings.reduceMotion == "off")
    }

    @Test func anExpiredOverlayShowsTheReadValue() async throws {
        let worker = StubWorker(capabilities: ["axSettings"])
        await worker.setReply("axStatus", result: ["colorFilter": "none"])
        let service = SimulatorService(simctl: RoutingSimctl(), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose, axRecheckDelay: .milliseconds(1), axPendingTTL: .zero)
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        try await service.control(SimulatorControlParams(sessionID: Self.device.sessionID, udid: Self.udid, setting: .colorFilter, value: "grayscale"))
        #expect(await service.deviceStates().first?.settings.colorFilter == "none")
        await service.awaitAXRecheck(udid: Self.udid)
    }

    /// A push never re-hellos (up to 90 s): `deviceStates` uses the cached capabilities.
    @Test func deviceStatesNeverAskForAHello() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let service = service(RoutingSimctl(), worker)
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        await worker.setCapabilities(["hid", "rotation"])
        await worker.holdNextCapabilities()
        #expect(await service.deviceStates().first?.capabilities == ["hid"])
        await worker.releaseCapabilities()
    }

    /// An older, slower read never overwrites a newer one.
    @Test func aSlowerOlderReadDoesNotOverwriteANewerOne() async throws {
        let simctl = ParkingSimctl(parkCall: 1, parked: "light\n", other: "dark\n")
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose)
        try await service.attach(Self.device)
        let slow = Task { await service.refreshSettings(udid: Self.udid, readAX: false) }
        await simctl.gate.waitParked()
        await service.refreshSettings(udid: Self.udid, readAX: false)
        #expect(await service.deviceStates().first?.settings.appearance == "dark")
        await simctl.gate.open()
        await slow.value
        #expect(await service.deviceStates().first?.settings.appearance == "dark")
    }

    /// A location set while the device detaches (and re-attaches) is not recorded for the new worker.
    @Test func aLocationSetAcrossADetachIsNotRecorded() async throws {
        let simctl = ParkingSimctl(parkCall: 1, parked: "", other: "", parkOn: "location")
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose)
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        let set = Task {
            try await service.control(SimulatorControlParams(sessionID: Self.device.sessionID, udid: Self.udid, setting: .locationSet, value: "1,2"))
        }
        await simctl.gate.waitParked()
        try await service.detach(Self.device)
        _ = try await service.attach(Self.device, holder: UUID(), wantsRing: false)
        await simctl.gate.open()
        try await set.value
        #expect(await service.deviceStates().first?.settings.location == nil)
    }

    /// A hold released while the attach waits on the ring: the attach fails before reading settings.
    @Test func aHoldReleasedDuringTheRingSkipsTheReadBack() async throws {
        let worker = StubWorker(holdRingStart: true)
        let simctl = RoutingSimctl()
        let service = service(simctl, worker)
        let first = UUID(), second = UUID()
        _ = try await service.attach(Self.device, holder: first, wantsRing: false)
        let reads = simctl.calls.count
        await worker.setCapabilities(["framebuffer"])
        let attaching = Task { try await service.attach(Self.device, holder: second, wantsRing: false) }
        await worker.waitUntilRingStartHeld()
        try await service.release(Self.device, holder: second)
        await worker.releaseRingStart()
        await #expect(throws: ProtocolError.self) { _ = try await attaching.value }
        #expect(simctl.calls.count == reads)
        #expect(await service.holders(udid: Self.udid) == [first])
    }

    @Test func aConnectionEndingThatDetachesReportsAChange() async throws {
        let service = service(RoutingSimctl(), StubWorker())
        let changes = Mutex(0)
        await service.setOnChange { changes.withLock { $0 += 1 } }
        let holder = UUID()
        _ = try await service.attach(Self.device, holder: holder, wantsRing: false)
        await service.connectionEnded(UUID())
        #expect(changes.withLock { $0 } == 1)
        await service.connectionEnded(holder)
        #expect(changes.withLock { $0 } == 2)
        #expect(await service.deviceStates().isEmpty)
    }
}

/// `SimulatorService.finishes(_:within:clock:)`: the AX read's budget wait.
@Suite(.timeLimit(.minutes(1))) struct SimulatorReadBudgetTests {
    /// The read finishing first cancels the budget timer: no sleeper is left on the clock per read.
    @Test func aReadFinishingFirstLeavesNoTimerBehind() async {
        let clock = ManualClock()
        let read = Task<Void, Never> {}
        #expect(await SimulatorService.finishes(read, within: .seconds(10), clock: clock))
        #expect(await pollUntil { clock.sleeperCount == 0 })
    }

    /// The budget passing first answers false and leaves the read running (never cancelled).
    @Test func theBudgetPassingFirstAnswersFalseWithoutCancellingTheRead() async {
        let clock = ManualClock()
        let gate = AsyncStream<Void>.makeStream()
        let read = Task<Void, Never> { for await _ in gate.stream { return } }
        let waiting = Task { await SimulatorService.finishes(read, within: .seconds(10), clock: clock) }
        await clock.waitForSleepers()
        clock.advance(by: .seconds(10))
        #expect(await waiting.value == false)
        #expect(read.isCancelled == false)
        gate.continuation.yield()
        await read.value
    }
}
