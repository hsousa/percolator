import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorActionTests {
    static let udid = "6F1D2B3A-0000-4000-8000-000000000001"
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private var device: SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: Self.udid) }

    static func listing(state: String) -> Data {
        Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"udid":"\#(udid)","name":"iPhone 17 Pro","state":"\#(state)","isAvailable":true}]}}"#.utf8)
    }

    private func make(_ worker: StubWorker, simctl: any SimctlRunning = FakeSimctl(responses: [])) -> SimulatorService {
        SimulatorService(simctl: simctl, workerFactory: { _ in worker }, attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
    }

    private func code(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do { try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    private func message(_ body: () async throws -> Void) async -> String? {
        do { try await body(); return nil } catch let error as ProtocolError { return error.message } catch { return "\(error)" }
    }

    @Test func homeAndLockGoToTheWorkerOnlyWhenAttached() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let service = make(worker)
        let lock = SimulatorButtonParams(sessionID: session, udid: Self.udid, button: .lock)
        #expect(await code { try await service.button(lock, connection: nil) } == .simulatorNotAttached)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.button(lock, connection: nil)
        #expect(await worker.requests.filter { $0.op == "button" }.map(\.args) == [["name": "lock"]])
        await worker.setReply("button", ok: false, message: "hid unavailable: no device")
        #expect(await code { try await service.button(lock, connection: nil) } == .simulatorUnavailable)
    }

    @Test func aWorkerRefusalSurfacesItsMessage() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        await worker.setReply("button", ok: false, message: "hid unavailable: no device")
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let home = SimulatorButtonParams(sessionID: session, udid: Self.udid, button: .home)
        #expect(await message { try await service.button(home, connection: nil) } == "hid unavailable: no device")
    }

    @Test func aConnectionThatDoesNotHoldTheDeviceIsRefusedEveryAction() async throws {
        let worker = StubWorker(capabilities: ["hid", "framebuffer"], fused: true)
        let service = make(worker)
        let holder = UUID(), stranger = UUID()
        _ = try await service.attach(device, holder: holder, wantsRing: false)
        let before = await worker.requests.count
        let home = SimulatorButtonParams(sessionID: session, udid: Self.udid, button: .home)
        #expect(await code { try await service.button(home, connection: stranger) } == .simulatorNotAttached)
        #expect(await code { _ = try await service.rotate(device, connection: stranger) } == .simulatorNotAttached)
        #expect(await code { try await service.recover(device, connection: stranger) } == .simulatorNotAttached)
        #expect(await worker.requests.count == before)
        #expect(await worker.recoverCalls == 0)
        #expect(await worker.invalidations == 0)
        // The holder itself is served.
        try await service.button(home, connection: holder)
        #expect(await worker.requests.last?.op == "button")
    }

    @Test func aFusedWorkersErrorReachesTheCallerAndRecordsNoOrientation() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        await worker.setThrowing("rotate", error: ProtocolError(code: .workerFuse, message: "stopped after repeated crashes"))
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await code { _ = try await service.rotate(device, connection: nil) } == .workerFuse)
        #expect(await service.orientation(udid: Self.udid) == 0)
    }

    @Test func aRefusedRotateRecordsNoOrientation() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        await worker.setReply("rotate", ok: false, message: "rotation unavailable")
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await message { _ = try await service.rotate(device, connection: nil) } == "rotation unavailable")
        #expect(await service.orientation(udid: Self.udid) == 0)
    }

    @Test func rotateTurnsRightAndRecordsTheWorkersDegrees() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        await worker.setReply("rotate", result: ["orientation": "landscapeRight", "degrees": "90"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(try await service.rotate(device, connection: nil) == 90)
        #expect(await worker.requests.last?.args == ["direction": "right"])
        #expect(await service.orientation(udid: Self.udid) == 90)
    }

    // MARK: rotate naming a turn (#1286)

    private func rotate(_ service: SimulatorService, direction: SimulatorRotateDirection? = nil,
                        orientation: SimulatorOrientation? = nil) async throws -> SimulatorRotated {
        try await service.rotate(SimulatorRotateParams(sessionID: session, udid: Self.udid, direction: direction, orientation: orientation),
                                 connection: nil)
    }

    @Test func aLeftTurnAsksTheWorkerToTurnLeft() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        await worker.trackRotation()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(try await rotate(service, direction: .left) == SimulatorRotated(orientation: .landscapeLeft, displayDegrees: 270))
        #expect(await worker.rotateDirections == ["left"])
        #expect(try await rotate(service, direction: .right) == SimulatorRotated(orientation: .portrait, displayDegrees: 0))
    }

    /// An orientation is one absolute `orientationSet`, never relative turns.
    @Test(arguments: SimulatorOrientation.allCases)
    func anOrientationIsOneAbsoluteSet(target: SimulatorOrientation) async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        await worker.trackRotation()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(try await rotate(service, orientation: target) == SimulatorRotated(orientation: target, displayDegrees: target.degrees))
        #expect(await worker.orientationSets == [target.rawValue])
        #expect(await worker.rotateDirections.isEmpty)
        #expect(await service.deviceOrientation(udid: Self.udid) == target.degrees)
    }

    @Test func anOrientationGoesThereAndBackAfterTurns() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        await worker.trackRotation()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await rotate(service, direction: .left)
        #expect(try await rotate(service, orientation: .landscapeRight).orientation == .landscapeRight)
        #expect(try await rotate(service, orientation: .portrait).orientation == .portrait)
        #expect(await worker.orientationSets == ["landscapeRight", "portrait"])
    }

    /// After a daemon restart the record reads portrait while the device may be turned: the set is sent anyway.
    @Test func theRecordedOrientationNeverSkipsTheSetButTheHoldIsChecked() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let params = SimulatorRotateParams(sessionID: session, udid: Self.udid, orientation: .portrait)
        #expect(await code { _ = try await service.rotate(params, connection: UUID()) } == .simulatorNotAttached)
        #expect(await worker.orientationSets.isEmpty)
        #expect(try await rotate(service, orientation: .portrait) == SimulatorRotated(orientation: .portrait, displayDegrees: 0))
        #expect(await worker.orientationSets == ["portrait"])
    }

    /// A set's reply without degrees still lands the device where it was asked to go.
    @Test func aSetReplyWithoutDegreesRecordsTheTarget() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(try await rotate(service, orientation: .landscapeLeft) == SimulatorRotated(orientation: .landscapeLeft, displayDegrees: 270))
    }

    @Test func anOrientationOnAnUnattachedDeviceIsRefused() async {
        let service = make(StubWorker())
        #expect(await code { _ = try await rotate(service, orientation: .landscapeLeft) } == .simulatorNotAttached)
    }

    @Test func aDirectionAndAnOrientationTogetherAreRefusedBeforeAnyTurn() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await code { _ = try await rotate(service, direction: .left, orientation: .portrait) } == .invalidRequest)
        #expect(await worker.rotateDirections.isEmpty)
    }

    /// A foldable's lit screen turns its picture apart from the device: the device rotation comes from `deviceDegrees`,
    /// and the answer shows both.
    @Test func aFoldableRecordsTheDeviceRotationApartFromThePictureTurn() async throws {
        let worker = StubWorker(capabilities: ["rotation", "fold"])
        await worker.setReply("rotate", result: ["degrees": "180", "deviceDegrees": "90"])
        await worker.setReply("orientationSet", result: ["degrees": "0", "deviceDegrees": "270"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(try await rotate(service, direction: .right) == SimulatorRotated(orientation: .landscapeRight, displayDegrees: 180))
        #expect(try await rotate(service, orientation: .landscapeLeft) == SimulatorRotated(orientation: .landscapeLeft, displayDegrees: 0))
        #expect(await worker.orientationSets == ["landscapeLeft"])
    }

    /// A refused set records nothing: the known orientation stays.
    @Test func aRefusedSetKeepsTheKnownOrientation() async throws {
        let worker = StubWorker(capabilities: ["rotation"])
        await worker.trackRotation()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await rotate(service, direction: .right)
        await worker.setReply("orientationSet", ok: false, message: "rotation unavailable")
        #expect(await message { _ = try await rotate(service, orientation: .landscapeLeft) } == "rotation unavailable")
        #expect(await service.deviceOrientation(udid: Self.udid) == 90)
    }

    @Test func theHandlerAnswersWhereANamedTurnLanded() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let worker = StubWorker(capabilities: ["rotation"])
        await worker.trackRotation()
        let service = make(worker)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
                                     hostID: ManagerFixture.host, gate: .test, simulators: service)
        let mine = UUID()
        _ = try await service.attach(device, holder: mine, wantsRing: false)
        let left = SimulatorRotateParams(sessionID: session, udid: Self.udid, direction: .left)
        #expect(await handler.handle(.simulatorRotate(left), connection: mine, isRemote: false)
            == .simulatorRotated(SimulatorRotated(orientation: .landscapeLeft, displayDegrees: 270)))
        let both = SimulatorRotateParams(sessionID: session, udid: Self.udid, direction: .left, orientation: .portrait)
        guard case .failure(let refused) = await handler.handle(.simulatorRotate(both), connection: mine, isRemote: false) else {
            Issue.record("both were served"); return
        }
        #expect(refused.code == .invalidRequest)
    }

    @Test func aRecordedOrientationIsReappliedToANewWorker() async throws {
        let first = StubWorker()
        await first.setReply("rotate", result: ["orientation": "landscapeLeft", "degrees": "270"])
        let second = StubWorker()
        let made = Mutex(0)
        let service = SimulatorService(simctl: FakeSimctl(responses: []),
                                       workerFactory: { _ in made.withLock { $0 += 1; return $0 == 1 ? first : second } },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose,
                                       warmGrace: .zero)
        let holder = UUID()
        _ = try await service.attach(device, holder: holder, wantsRing: false)
        _ = try await service.rotate(device, connection: nil)
        try await service.release(device, holder: holder)
        _ = try await service.attach(device, holder: holder, wantsRing: false)
        #expect(await second.requests.first { $0.op == "orientationSet" }?.args == ["value": "landscapeLeft"])
    }

    @Test(arguments: [(90, "landscapeRight"), (180, "portraitUpsideDown"), (270, "landscapeLeft"), (0, nil)] as [(Int, String?)])
    func everyOrientationMapsToItsName(degrees: Int, name: String?) async throws {
        let first = StubWorker()
        await first.setReply("rotate", result: ["degrees": String(degrees)])
        let second = StubWorker()
        let made = Mutex(0)
        let service = SimulatorService(simctl: FakeSimctl(responses: []),
                                       workerFactory: { _ in made.withLock { $0 += 1; return $0 == 1 ? first : second } },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        try await service.attach(device)
        _ = try await service.rotate(device, connection: nil)
        try await service.detach(device)
        try await service.attach(device)
        #expect(await second.requests.filter { $0.op == "orientationSet" }.map(\.args) == (name.map { [["value": $0]] } ?? []))
    }

    @Test func anAlreadyAttachedWorkerIsNotReoriented() async throws {
        let worker = StubWorker()
        await worker.setReply("rotate", result: ["degrees": "90"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.rotate(device, connection: nil)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await worker.requests.contains { $0.op == "orientationSet" } == false)
    }

    @Test func eraseWhileBootedIsRefusedAndNothingIsErased() async throws {
        let simctl = FakeSimctl(responses: [Self.listing(state: "Booted")])
        let service = make(StubWorker(), simctl: simctl)
        #expect(await code { try await service.erase(device) } == .invalidRequest)
        #expect(simctl.calls == [["list", "devices", "-j"]])
    }

    /// Answers the listing (in `state`) and `erase` by argv: attach/control/recover read-backs don't consume them.
    static func routed(state: String) -> RoutingSimctl {
        let simctl = RoutingSimctl()
        simctl.on(["list", "devices", "-j"], String(decoding: listing(state: state), as: UTF8.self))
        simctl.on(["erase", udid], "")
        return simctl
    }

    @Test func eraseWhileBootedKeepsTheAttachment() async throws {
        let worker = StubWorker()
        let simctl = Self.routed(state: "Booted")
        let service = make(worker, simctl: simctl)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await message { try await service.erase(device) } == "Shut down the simulator before erasing it")
        #expect(await service.isAttached(Self.udid))
        #expect(await worker.stopped == false)
    }

    @Test func eraseOfAShutDownDeviceDropsEveryHoldThenErases() async throws {
        let worker = StubWorker()
        let simctl = Self.routed(state: "Shutdown")
        let service = make(worker, simctl: simctl)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.erase(device)
        #expect(simctl.calls.last == ["erase", Self.udid])
        #expect(await service.isAttached(Self.udid) == false)
        #expect(await service.holders(udid: Self.udid).isEmpty)
        #expect(await worker.stopped)
    }

    @Test func eraseForgetsTheRecordedOrientation() async throws {
        let first = StubWorker()
        await first.setReply("rotate", result: ["degrees": "90"])
        let second = StubWorker()
        let made = Mutex(0)
        let simctl = FakeSimctl(responses: [Self.listing(state: "Shutdown"), Data()])
        let service = SimulatorService(simctl: simctl,
                                       workerFactory: { _ in made.withLock { $0 += 1; return $0 == 1 ? first : second } },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        try await service.attach(device)
        _ = try await service.rotate(device, connection: nil)
        try await service.erase(device)
        #expect(await service.orientation(udid: Self.udid) == 0)
        try await service.attach(device)
        #expect(await second.requests.contains { $0.op == "orientationSet" } == false)
    }

    @Test func aFailedSimctlEraseIsUnavailableWithItsText() async throws {
        let simctl = FakeSimctl(script: [.success(Self.listing(state: "Shutdown")),
                                         .failure(SimctlError.failed(status: 1, message: "Unable to erase"))])
        let service = make(StubWorker(), simctl: simctl)
        do {
            try await service.erase(device)
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable && error.message == "Unable to erase")
        }
    }

    @Test func eraseOfAnUnlistedDeviceIsNotFound() async throws {
        let service = make(StubWorker(), simctl: FakeSimctl(responses: [Data(#"{"devices":{}}"#.utf8)]))
        #expect(await code { try await service.erase(device) } == .notFound)
    }

    @Test func eraseValidatesTheUdidBeforeListing() async throws {
        let simctl = FakeSimctl(responses: [])
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher())
        let bad = SimulatorDeviceParams(sessionID: session, udid: "-rf")
        #expect(await code { try await service.erase(bad) } == .invalidRequest)
        #expect(simctl.calls.isEmpty)
    }

    @Test func recoverWhenNotFusedOnlyReHellosAndNeverRelaunches() async throws {
        let worker = StubWorker(capabilities: ["framebuffer"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let before = await worker.requests.count
        try await service.recover(device, connection: nil)
        #expect(await worker.recoverCalls == 0)
        #expect(await worker.invalidations == 1)
        #expect(await worker.requests.count == before)
    }

    @Test func recoverWhenFusedClearsTheFuseAndReasksTheRing() async throws {
        let worker = StubWorker(capabilities: ["framebuffer"], fused: true)
        await worker.setReply("ringStart", result: ["name": "/percolator-test-unlinked", "width": "4", "height": "2"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.recover(device, connection: nil)
        #expect(await worker.recoverCalls == 1)
        #expect(await worker.requests.last?.op == "ringStart")
    }

    /// A tool's hold started no ring (#291): its recover relaunches the worker by a hello, never a frame pump (#1286).
    @Test func recoverOfAToolOnlyWorkerStartsNoRing() async throws {
        let worker = StubWorker(capabilities: ["framebuffer", "rotation"], fused: true)
        await worker.trackRotation()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false, startsRing: false)
        _ = try await service.rotate(SimulatorRotateParams(sessionID: session, udid: Self.udid, direction: .left), connection: nil)
        try await service.recover(device, connection: nil)
        #expect(await worker.recoverCalls == 1)
        #expect(await worker.requests.contains { $0.op == "ringStart" } == false)
        // The relaunched child starts portrait: the recorded rotation is replayed.
        #expect(await worker.orientationSets == ["landscapeLeft"])
    }

    @Test func recoverPicksUpTheReHelloedCapabilities() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        await worker.setCapabilities(["hid", "axSettings"])
        try await service.recover(device, connection: nil)
        #expect(await service.capabilities(udid: Self.udid) == ["hid", "axSettings"])
    }

    @Test func recoverUnattachedIsUnavailable() async {
        let service = make(StubWorker())
        #expect(await code { try await service.recover(device, connection: nil) } == .simulatorNotAttached)
    }

    /// Through `RequestHandler`: each action answers `.accepted` and carries the request's connection (a connection
    /// without a hold is refused).
    @Test func theHandlerRoutesEveryActionWithItsConnection() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        await worker.setReply("rotate", result: ["degrees": "90"])
        let simctl = Self.routed(state: "Shutdown")
        let service = make(worker, simctl: simctl)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
                                     hostID: ManagerFixture.host, gate: .test, simulators: service)
        let mine = UUID(), other = UUID()
        _ = try await service.attach(device, holder: mine, wantsRing: false)
        let home = SimulatorButtonParams(sessionID: session, udid: Self.udid, button: .home)
        #expect(await handler.handle(.simulatorButton(home), connection: mine, isRemote: false) == .accepted)
        #expect(await handler.handle(.simulatorRotate(SimulatorRotateParams(sessionID: device.sessionID, udid: device.udid)), connection: mine, isRemote: false) == .accepted)
        #expect(await handler.handle(.simulatorRecover(device), connection: mine, isRemote: false) == .accepted)
        guard case .failure(let refused) = await handler.handle(.simulatorButton(home), connection: other, isRemote: false) else {
            Issue.record("a connection without a hold was served"); return
        }
        #expect(refused.code == .simulatorNotAttached)
        #expect(await service.orientation(udid: Self.udid) == 90)
        #expect(await worker.invalidations == 1)
        #expect(await handler.handle(.simulatorErase(device), connection: other, isRemote: false) == .accepted)
        #expect(simctl.calls.last == ["erase", Self.udid])
        #expect(await service.isAttached(Self.udid) == false)
    }

    /// A service whose first worker rotates to `degrees` and whose later workers are `next` (a fresh `StubWorker` when nil).
    private func rotatedService(degrees: Int, next: (any SimWorking)? = nil) async throws -> SimulatorService {
        let first = StubWorker()
        await first.setReply("rotate", result: ["degrees": String(degrees)])
        let made = Mutex(0)
        let service = SimulatorService(simctl: FakeSimctl(responses: []),
                                       workerFactory: { _ in made.withLock { $0 += 1; return $0 == 1 ? first : (next ?? StubWorker()) } },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        try await service.attach(device)
        _ = try await service.rotate(device, connection: nil)
        try await service.detach(device)
        return service
    }

    @Test func aNewWorkerIsOrientedBeforeAnyCallerCanReachIt() async throws {
        let box = Mutex<SimulatorService?>(nil)
        let probe = ProbeWorker { op in
            guard op == "orientationSet", let service = box.withLock({ $0 }) else { return }
            #expect(await service.isAttached(Self.udid) == false)
        }
        let service = try await rotatedService(degrees: 180, next: probe)
        box.withLock { $0 = service }
        try await service.attach(device)
        #expect(await probe.ops == ["orientationSet"])
        #expect(await service.isAttached(Self.udid))
    }

    @Test func aDetachWhileOrientingANewWorkerStopsItAndFailsTheAttach() async throws {
        let box = Mutex<SimulatorService?>(nil)
        let probe = ProbeWorker { op in
            guard op == "orientationSet", let service = box.withLock({ $0 }) else { return }
            try? await service.detach(SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"),
                                                            udid: Self.udid))
        }
        let service = try await rotatedService(degrees: 90, next: probe)
        box.withLock { $0 = service }
        #expect(await code { try await service.attach(device) } == .simulatorUnavailable)
        #expect(await service.isAttached(Self.udid) == false)
        #expect(await probe.stopped)
    }

    @Test func aFusedRecoverReappliesTheRecordedOrientationToTheRelaunchedWorker() async throws {
        let worker = StubWorker(capabilities: ["framebuffer"], fused: true)
        await worker.setReply("ringStart", result: ["name": "/percolator-test-unlinked", "width": "4", "height": "2"])
        await worker.setReply("rotate", result: ["degrees": "270"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.rotate(device, connection: nil)
        try await service.recover(device, connection: nil)
        let ops = await worker.requests.map(\.op)
        #expect(ops.suffix(2) == ["ringStart", "orientationSet"])
        #expect(await worker.requests.last?.args == ["value": "landscapeLeft"])
    }

    @Test func anUnfusedRecoverSendsNoOrientation() async throws {
        let worker = StubWorker(capabilities: ["framebuffer"])
        await worker.setReply("rotate", result: ["degrees": "90"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.rotate(device, connection: nil)
        try await service.recover(device, connection: nil)
        #expect(await worker.requests.contains { $0.op == "orientationSet" } == false)
    }

    @Test func aRotateReplyWithoutDegreesKeepsTheKnownOrientation() async throws {
        let worker = StubWorker()
        await worker.setReply("rotate", result: ["degrees": "90"])
        let service = make(worker)
        try await service.attach(device)
        _ = try await service.rotate(device, connection: nil)
        await worker.setReply("rotate", result: ["orientation": "landscapeRight"])
        #expect(try await service.rotate(device, connection: nil) == 90)
        #expect(await service.orientation(udid: Self.udid) == 90)
    }

    @Test func aRotateWhoseWorkerWasDetachedAcrossTheAwaitRecordsNothing() async throws {
        let box = Mutex<SimulatorService?>(nil)
        let probe = ProbeWorker(rotateDegrees: "90") { op in
            guard op == "rotate", let service = box.withLock({ $0 }) else { return }
            try? await service.detach(SimulatorDeviceParams(sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"),
                                                            udid: Self.udid))
        }
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in probe },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        box.withLock { $0 = service }
        try await service.attach(device)
        #expect(await code { _ = try await service.rotate(device, connection: nil) } == .simulatorUnavailable)
        #expect(await service.orientation(udid: Self.udid) == 0)
    }
}

/// Runs `onSend(op)` inside each `send` (before replying ok), so a test can act while the service awaits the worker.
private actor ProbeWorker: SimWorking {
    private(set) var ops: [String] = []
    private(set) var stopped = false
    private let rotateDegrees: String?
    private let onSend: @Sendable (String) async -> Void
    init(rotateDegrees: String? = nil, onSend: @escaping @Sendable (String) async -> Void) {
        self.rotateDegrees = rotateDegrees
        self.onSend = onSend
    }
    var status: SimWorkerStatus { stopped ? .stopped : .running }
    func send(_ request: SimWorkerRequest) async throws -> SimWorkerReply {
        ops.append(request.op)
        await onSend(request.op)
        let result = request.op == "rotate" ? rotateDegrees.map { ["degrees": $0] } : nil
        return SimWorkerReply(id: request.id, ok: true, message: nil, result: result)
    }
    func stop() async { stopped = true }
    func capabilities() async throws -> Set<String> { [] }
    func recover() async {}
}
