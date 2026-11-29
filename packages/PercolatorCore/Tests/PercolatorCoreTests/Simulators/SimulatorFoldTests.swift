import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorFoldTests {
    static let udid = "6F1D2B3A-0000-4000-8000-000000000001"
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private var device: SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: Self.udid) }
    private func fold(_ angle: Double) -> SimulatorFoldParams {
        SimulatorFoldParams(sessionID: session, udid: Self.udid, angle: angle)
    }

    private func make(_ worker: StubWorker) -> SimulatorService {
        SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                         validator: SimulatorProvider.validateLoose)
    }

    private func code(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do { try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    private func foldable(hangOps: Set<String> = []) async -> StubWorker {
        let worker = StubWorker(capabilities: ["hid", "rotation", "fold"], hangOps: hangOps)
        await worker.setReply("foldStatus", result: ["angle": "180.000", "screen": "inner", "degrees": "90"])
        await worker.setReply("fold", result: ["angle": "0.000", "screen": "cover", "degrees": "0"])
        return worker
    }

    @Test func foldStoresTheHingeAndPushesState() async throws {
        let worker = await foldable()
        let service = make(worker)
        let pushes = PushCounter()
        await service.setOnChange { await pushes.bump() }
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let before = await pushes.count
        try await service.fold(fold(0), connection: nil)
        let sent = await worker.requests.last { $0.op == "fold" }
        #expect(sent?.args["angle"] == "0.000")
        #expect(await service.hinge(udid: Self.udid) == 0)
        let state = try #require(await service.deviceStates().first)
        #expect(state.foldable == true && state.hinge == 0)
        #expect(await pushes.count == before + 1)
    }

    @Test func attachSeedsTheHingeAndPictureOrientationFromTheWorker() async throws {
        let service = make(await foldable())
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await service.hinge(udid: Self.udid) == 180)
        #expect(await service.orientation(udid: Self.udid) == 90)
    }

    @Test func theRepliesDegreesBecomeThePictureOrientation() async throws {
        let worker = await foldable()
        await worker.setReply("fold", result: ["angle": "0.000", "screen": "cover", "degrees": "270"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.fold(fold(0), connection: nil)
        #expect(await service.orientation(udid: Self.udid) == 270)
    }

    @Test(arguments: [-1.0, -0.001, 180.001, 181, .nan, .infinity, -.infinity])
    func anOutOfRangeAngleIsRefusedWithoutAWorkerRequest(angle: Double) async throws {
        let worker = await foldable()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let before = await worker.requests.count
        #expect(await code { try await service.fold(fold(angle), connection: nil) } == .invalidRequest)
        #expect(await worker.requests.count == before)
        #expect(await service.hinge(udid: Self.udid) == 180)
    }

    @Test func aNonFoldableDeviceIsRefusedAndNothingIsSent() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let before = await worker.requests.count
        #expect(await code { try await service.fold(fold(90), connection: nil) } == .simulatorUnavailable)
        #expect(await worker.requests.count == before)
        let state = try #require(await service.deviceStates().first)
        #expect(state.foldable == nil && state.hinge == nil)
    }

    @Test func foldNeedsAnAttachedDeviceAndAHolder() async throws {
        let worker = await foldable()
        let service = make(worker)
        #expect(await code { try await service.fold(fold(90), connection: nil) } == .simulatorNotAttached)
        let holder = UUID()
        _ = try await service.attach(device, holder: holder, wantsRing: false)
        #expect(await code { try await service.fold(fold(90), connection: UUID()) } == .simulatorNotAttached)
        try await service.fold(fold(90), connection: holder)
    }

    @Test func aWorkerRefusalSurfacesAndKeepsTheHinge() async throws {
        let worker = await foldable()
        await worker.setReply("fold", ok: false, message: "hinge send failed: boom")
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        do { try await service.fold(fold(0), connection: nil); Issue.record("expected a refusal") } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable && error.message == "hinge send failed: boom")
        }
        #expect(await service.hinge(udid: Self.udid) == 180)
    }

    @Test func detachClearsTheHingeAndAReattachReseedsIt() async throws {
        let worker = await foldable()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.fold(fold(0), connection: nil)
        try await service.detach(device)
        #expect(await service.hinge(udid: Self.udid) == nil)
        #expect(await service.deviceStates().isEmpty)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await service.hinge(udid: Self.udid) == 180)
    }

    @Test func aFailedSeedLeavesTheHingeUnknown() async throws {
        let worker = StubWorker(capabilities: ["fold"])
        await worker.setReply("foldStatus", ok: false, message: "fold unavailable")
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await service.hinge(udid: Self.udid) == nil)
        let state = try #require(await service.deviceStates().first)
        #expect(state.foldable == true && state.hinge == nil)
    }

    private func parkedFold(_ worker: StubWorker, _ service: SimulatorService) async -> Task<Void, any Error> {
        let params = fold(0)
        let task = Task { try await service.fold(params, connection: nil) }
        while await !worker.requests.contains(where: { $0.op == "fold" }) { await Task.yield() }
        return task
    }

    private func failure(_ task: Task<Void, any Error>) async -> ProtocolError? {
        do { try await task.value; return nil } catch { return error as? ProtocolError }
    }

    @Test func shutdownAllClearsTheHinge() async throws {
        let service = make(await foldable())
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.fold(fold(0), connection: nil)
        #expect(await service.hinge(udid: Self.udid) == 0)
        await service.shutdownAll()
        #expect(await service.hinge(udid: Self.udid) == nil)
    }

    @Test func aWorkerDetachedAcrossTheFoldRecordsNothing() async throws {
        let worker = await foldable(hangOps: ["fold"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let task = await parkedFold(worker, service)
        try await service.detach(device)
        await worker.unhang("fold")
        let error = await failure(task)
        #expect(error?.code == .simulatorUnavailable && error?.message == "The simulator was detached while folding")
        #expect(await service.hinge(udid: Self.udid) == nil)
        // The picture turn went with the worker; the device itself was never rotated.
        #expect(await service.orientation(udid: Self.udid) == 0)
    }

    // MARK: device rotation vs picture turn

    /// The inner screen's own turn (90) is what clients show, never what a new worker is rotated to: re-attaching a Duo
    /// with the inner screen lit must not turn the real device (and so never keeps turning it).
    @Test func anInnerLitPictureTurnIsNeverReplayedAsADeviceRotation() async throws {
        let worker = await foldable()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await service.orientation(udid: Self.udid) == 90)
        #expect(await service.deviceOrientation(udid: Self.udid) == 0)
        for _ in 0..<2 {
            try await service.detach(device)
            _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        }
        #expect(await !worker.requests.contains { $0.op == "orientationSet" })
        #expect(await service.orientation(udid: Self.udid) == 90)
    }

    @Test func aRealRotateIsReplayedOnReattachAsTheDeviceRotation() async throws {
        let worker = await foldable()
        await worker.setReply("rotate", result: ["orientation": "portraitUpsideDown", "degrees": "180", "deviceDegrees": "90"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(try await service.rotate(device, connection: nil) == 180)
        #expect(await service.orientation(udid: Self.udid) == 180)
        #expect(await service.deviceOrientation(udid: Self.udid) == 90)
        try await service.detach(device)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let replayed = await worker.requests.filter { $0.op == "orientationSet" }.map { $0.args["value"] }
        #expect(replayed == ["landscapeRight"])
        // The new worker's seed shows its own picture turn again.
        #expect(await service.orientation(udid: Self.udid) == 90)
    }

    @Test func aSingleScreenRotateWithoutDeviceDegreesIsReplayedAsBefore() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        await worker.setReply("rotate", result: ["orientation": "landscapeRight", "degrees": "90"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.rotate(device, connection: nil)
        try await service.detach(device)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await worker.requests.filter { $0.op == "orientationSet" }.map { $0.args["value"] } == ["landscapeRight"])
        #expect(await service.orientation(udid: Self.udid) == 90)
    }

    // MARK: angle formatting

    @Test func aNegativeZeroAngleIsSentUnsigned() async throws {
        let worker = await foldable()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.fold(fold(-0.0), connection: nil)
        #expect(await worker.requests.last { $0.op == "fold" }?.args["angle"] == "0.000")
        #expect(await service.hinge(udid: Self.udid)?.sign == .plus)
    }

    // MARK: refused fold

    /// The helper may have stopped mid-ease: the refusal re-reads `foldStatus`, so the recorded hinge is the worker's.
    @Test func aRefusedFoldReseedsTheHingeFromTheWorker() async throws {
        let worker = await foldable()
        await worker.setReply("fold", result: ["angle": "42.000", "screen": "inner", "degrees": "90"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.fold(fold(42), connection: nil)
        #expect(await service.hinge(udid: Self.udid) == 42)
        await worker.setReply("fold", ok: false, message: "hinge send failed: timed out")
        await worker.setReply("foldStatus", result: ["angle": "0.000", "screen": "cover", "degrees": "0"])
        #expect(await code { try await service.fold(fold(180), connection: nil) } == .simulatorUnavailable)
        #expect(await service.hinge(udid: Self.udid) == 0)
        #expect(await service.innerLit(udid: Self.udid) == false)
    }

    // MARK: screenshot display

    @Test func theScreenshotCapturesTheLitScreensDisplay() async throws {
        let worker = await foldable()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
        let simctl = FakeSimctl(responses: [png, png])
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose)
        // In-process attach: no read-back, so the queued PNGs reach the screenshots.
        try await service.attach(device)
        #expect(await service.innerLit(udid: Self.udid) == true)
        _ = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: Self.udid, attachTo: nil))
        try await service.fold(fold(0), connection: nil)
        _ = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: Self.udid, attachTo: nil))
        let displays = simctl.calls.filter { $0.contains("screenshot") }.compactMap { $0.first { $0.hasPrefix("--display=") } }
        #expect(displays == ["--display=primary-1", "--display=primary"])
    }

    @Test func detachForgetsTheLitScreen() async throws {
        let service = make(await foldable())
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.detach(device)
        #expect(await service.innerLit(udid: Self.udid) == nil)
    }

    // MARK: boot after attach

    /// A Duo attached while shut down said hello with no screens (no `fold`); booting it re-reads the capabilities and
    /// seeds the hinge without re-opening the tab.
    @Test func aDeviceBootedAfterAttachBecomesFoldable() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        await worker.setReply("foldStatus", result: ["angle": "180.000", "screen": "inner", "degrees": "90"])
        let service = make(worker)
        let pushes = PushCounter()
        await service.setOnChange { await pushes.bump() }
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(try #require(await service.deviceStates().first).foldable == nil)
        await worker.setCapabilities(["hid", "rotation", "fold"])
        let before = await pushes.count
        try await service.boot(device)
        await service.awaitCapabilityRefresh(udid: Self.udid)
        let state = try #require(await service.deviceStates().first)
        #expect(state.foldable == true && state.hinge == 180)
        #expect(await worker.invalidations >= 1)
        #expect(await pushes.count >= before + 2)
        try await service.fold(fold(90), connection: nil)
    }

    /// Booted from Xcode/simctl (no `simulator.boot`): the device list showing the attached udid turn booted re-reads
    /// its capabilities; the first sight only records the state.
    @Test func aListedBootOfAnAttachedDeviceRereadsItsCapabilities() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        await worker.setReply("foldStatus", result: ["angle": "0.000", "screen": "cover", "degrees": "0"])
        let simctl = RoutingSimctl()
        let listed = { (state: String) in
            simctl.on(["list", "devices", "-j"], String(decoding: SimulatorActionTests.listing(state: state), as: UTF8.self))
        }
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        listed("Booted")
        _ = try await service.list()
        await service.awaitCapabilityRefresh(udid: Self.udid)
        #expect(await worker.invalidations == 0)
        listed("Shutdown")
        _ = try await service.list()
        await worker.setCapabilities(["hid", "rotation", "fold"])
        listed("Booted")
        _ = try await service.list()
        await service.awaitCapabilityRefresh(udid: Self.udid)
        #expect(await worker.invalidations == 1)
        let state = try #require(await service.deviceStates().first)
        #expect(state.foldable == true && state.hinge == 0)
    }

    @Test func bootingAnUnattachedDeviceReadsNoCapabilities() async throws {
        let worker = StubWorker(capabilities: ["fold"])
        let service = make(worker)
        try await service.boot(device)
        await service.awaitCapabilityRefresh(udid: Self.udid)
        #expect(await worker.invalidations == 0)
        #expect(await service.deviceStates().isEmpty)
    }

    /// #1103: attached in the second the Duo booted, the hello saw one screen. The worker's frame source finds both
    /// later and announces it with a `pose` event: the capabilities are re-read, the device becomes foldable.
    @Test func aPoseFromAWorkerWithoutFoldRereadsItsCapabilities() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation", "framebuffer"])
        await worker.setReply("foldStatus", result: ["angle": "180.000", "screen": "inner", "degrees": "0"])
        let service = make(worker)
        let pushes = PushCounter()
        await service.setOnChange { await pushes.bump() }
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        await worker.setCapabilities(["hid", "rotation", "framebuffer", "fold"])
        let before = await pushes.count
        await worker.emit(pose(0, "inner", 180))
        await service.settlePoseEvents()
        await service.awaitCapabilityRefresh(udid: Self.udid)
        #expect(await worker.invalidations == 1)
        let state = try #require(await service.deviceStates().first)
        #expect(state.foldable == true && state.hinge == 180)
        #expect(await pushes.count >= before + 1)
        try await service.fold(fold(90), connection: nil)
    }

    /// A pose from a worker that already has `fold` is a plain pose: no capability re-read.
    @Test func aPoseFromAFoldableWorkerDoesNotRereadCapabilities() async throws {
        let worker = await foldable()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        await worker.emit(pose(0, "cover", 0))
        await service.settlePoseEvents()
        await service.awaitCapabilityRefresh(udid: Self.udid)
        #expect(await worker.invalidations == 0)
    }

    /// A tool-only attach runs no frame pump (no pose events): a fold refused for a missing `fold` re-reads the hello
    /// once first, so a Duo whose hello came during boot folds.
    @Test func aFoldWithoutTheCapabilityRereadsTheHelloOnceBeforeRefusing() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        await worker.setReply("foldStatus", result: ["angle": "180.000", "screen": "inner", "degrees": "0"])
        await worker.setReply("fold", result: ["angle": "90.000", "screen": "inner", "degrees": "0"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        await worker.setCapabilities(["hid", "rotation", "fold"])
        try await service.fold(fold(90), connection: nil)
        #expect(await worker.invalidations == 1)
        #expect(await service.hinge(udid: Self.udid) == 90)
    }

    @Test func aStillNonFoldableDeviceIsRefusedAfterOneReread() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await code { try await service.fold(fold(90), connection: nil) } == .simulatorUnavailable)
        #expect(await worker.invalidations == 1)
        #expect(await worker.requests.contains { $0.op == "fold" } == false)
    }

    @Test func aWorkerDetachedDuringTheFoldsRereadRecordsNothing() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        await worker.setCapabilities(["hid", "rotation", "fold"])
        await worker.holdNextCapabilities()
        let folding = Task { try await service.fold(fold(90), connection: nil) }
        await worker.waitUntilHelloHeld()
        try await service.detach(device)
        await worker.releaseCapabilities()
        #expect(await failure(folding)?.code == .simulatorUnavailable)
        #expect(await worker.requests.contains { $0.op == "fold" } == false)
    }

    @Test func aWorkerReplacedAcrossTheFoldRecordsNothing() async throws {
        let worker = await foldable(hangOps: ["fold"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let task = await parkedFold(worker, service)
        try await service.detach(device)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        await worker.unhang("fold")
        #expect(await failure(task)?.message == "The simulator was detached while folding")
        #expect(await service.hinge(udid: Self.udid) == 180)
    }

    @Test func shutdownAllDuringAFoldRecordsNothing() async throws {
        let worker = await foldable(hangOps: ["fold"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let task = await parkedFold(worker, service)
        await service.shutdownAll()
        await worker.unhang("fold")
        #expect(await failure(task)?.message == "The simulator was detached while folding")
        #expect(await service.hinge(udid: Self.udid) == nil)
    }

    @Test func aReplyWithoutAnAngleFallsBackToTheRequestedOne() async throws {
        let worker = await foldable()
        await worker.setReply("fold", result: ["degrees": "180"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.fold(fold(42), connection: nil)
        #expect(await service.hinge(udid: Self.udid) == 42)
        #expect(await service.orientation(udid: Self.udid) == 180)
    }

    @Test(arguments: ["999", "nan", "-1"])
    func aHostileReplyAngleFallsBackAndAHostileTurnIsIgnored(angle: String) async throws {
        let worker = await foldable()
        await worker.setReply("fold", result: ["angle": angle, "degrees": "45"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.fold(fold(30), connection: nil)
        #expect(await service.hinge(udid: Self.udid) == 30)
        #expect(await service.orientation(udid: Self.udid) == 90)
    }

    @Test func aThrownWorkerErrorPassesThroughAndKeepsTheHinge() async throws {
        let worker = await foldable()
        await worker.setThrowing("fold", error: ProtocolError(code: .workerFuse, message: "stopped after repeated crashes"))
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let error = await failure(Task { try await service.fold(fold(0), connection: nil) })
        #expect(error?.code == .workerFuse && error?.message == "stopped after repeated crashes")
        #expect(await service.hinge(udid: Self.udid) == 180)
        #expect(await service.orientation(udid: Self.udid) == 90)
    }

    @Test func anOutOfRangeSeedAngleLeavesTheHingeUnknown() async throws {
        let worker = await foldable()
        await worker.setReply("foldStatus", result: ["angle": "999", "degrees": "270"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await service.hinge(udid: Self.udid) == nil)
        #expect(await service.orientation(udid: Self.udid) == 0)
    }

    @Test func anOutOfRangeSeedTurnIsIgnoredButTheHingeKept() async throws {
        let worker = await foldable()
        await worker.setReply("foldStatus", result: ["angle": "90", "degrees": "45"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        #expect(await service.hinge(udid: Self.udid) == 90)
        #expect(await service.orientation(udid: Self.udid) == 0)
    }

    private func pose(_ degrees: Int?, _ screen: String?, _ angle: Double?) -> SimWorkerEvent {
        SimWorkerEvent(event: "pose", degrees: degrees, screen: screen, angle: angle)
    }

    @Test func anExternalPoseEventUpdatesTheFoldRecordAndPushesOnce() async throws {
        let worker = await foldable()
        let service = make(worker)
        let pushes = PushCounter()
        await service.setOnChange { await pushes.bump() }
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let before = await pushes.count
        await worker.emit(pose(270, "cover", 0))
        await service.settlePoseEvents()
        #expect(await service.hinge(udid: Self.udid) == 0)
        #expect(await service.innerLit(udid: Self.udid) == false)
        #expect(await service.orientation(udid: Self.udid) == 270)
        #expect(await service.deviceOrientation(udid: Self.udid) == 0)   // never the replayed device rotation
        #expect(await pushes.count == before + 1)
        await worker.emit(pose(270, "cover", 0))                          // nothing changed: nothing pushed
        await service.settlePoseEvents()
        #expect(await pushes.count == before + 1)
    }

    @Test func eventsApplyInOrder() async throws {
        let worker = await foldable()
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        for index in 0..<20 { await worker.emit(pose(index.isMultiple(of: 2) ? 0 : 90, index.isMultiple(of: 2) ? "cover" : "inner", index.isMultiple(of: 2) ? 0 : 180)) }
        await worker.emit(pose(180, "inner", 120))
        await service.settlePoseEvents()
        #expect(await service.orientation(udid: Self.udid) == 180)
        #expect(await service.hinge(udid: Self.udid) == 120)
        #expect(await service.innerLit(udid: Self.udid) == true)
    }

    @Test func hostileEventValuesChangeNothingAndPushNothing() async throws {
        let worker = await foldable()
        let service = make(worker)
        let pushes = PushCounter()
        await service.setOnChange { await pushes.bump() }
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let before = await pushes.count
        await worker.emit(pose(45, "weird", 181))
        await worker.emit(pose(nil, nil, .nan))
        await worker.emit(SimWorkerEvent(event: "other", degrees: 0, screen: "cover", angle: 0))
        await service.settlePoseEvents()
        #expect(await service.hinge(udid: Self.udid) == 180)
        #expect(await service.orientation(udid: Self.udid) == 90)
        #expect(await pushes.count == before)
    }

    @Test func aNonFoldableWorkersEventIsIgnored() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        let service = make(worker)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        await worker.emit(pose(90, "inner", 180))
        await service.settlePoseEvents()
        let state = try #require(await service.deviceStates().first)
        #expect(state.foldable == nil && state.hinge == nil)
        #expect(await service.folds.isEmpty)
        #expect(await service.orientation(udid: Self.udid) == 0)
    }

    @Test func aTornDownWorkersLateEventDoesNotResurrectState() async throws {
        let worker = await foldable()
        let service = make(worker)
        let pushes = PushCounter()
        await service.setOnChange { await pushes.bump() }
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        await service.shutdownAll()
        let before = await pushes.count
        await worker.emit(pose(270, "cover", 0))
        await service.settlePoseEvents()
        #expect(await service.folds.isEmpty)
        #expect(await service.hinge(udid: Self.udid) == nil)
        #expect(await pushes.count == before)
    }

    @Test func anEventEmittedWhileTheHelloIsStillRunningIsIgnored() async throws {
        // The handler is registered before the hello, the token and capabilities only after it: nothing may be recorded
        // (or pushed) from an event in that window.
        let worker = StubWorker(holdCapabilities: true, capabilities: ["hid", "rotation", "fold"])
        await worker.setReply("foldStatus", result: ["angle": "180.000", "screen": "inner", "degrees": "90"])
        let service = make(worker)
        let pushes = PushCounter()
        await service.setOnChange { await pushes.bump() }
        let attach = Task { [device] in _ = try await service.attach(device, holder: UUID(), wantsRing: false) }
        await worker.waitUntilHelloHeld()
        await worker.emit(pose(0, "cover", 0))
        await service.settlePoseEvents()
        #expect(await service.folds.isEmpty)
        #expect(await pushes.count == 0)
        await worker.releaseCapabilities()
        try await attach.value
        #expect(await service.hinge(udid: Self.udid) == 180)           // the seed
    }

    @Test func aReplacedWorkersLateEventDoesNotTouchTheNewWorkersRecord() async throws {
        // Both workers have `fold`, so only the attach token tells the old one apart.
        let first = await foldable()
        let second = await foldable()
        let workers = WorkerQueue([first, second])
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in workers.next() },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        try await service.detach(device)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        let pushes = PushCounter()
        await service.setOnChange { await pushes.bump() }
        let before = await service.folds
        #expect(before[Self.udid]?.hinge == 180)
        await first.emit(pose(270, "cover", 0))
        await service.settlePoseEvents()
        #expect(await service.folds == before)
        #expect(await pushes.count == 0)
        await second.emit(pose(270, "cover", 0))                       // the registered worker's own event applies
        await service.settlePoseEvents()
        #expect(await service.hinge(udid: Self.udid) == 0)
        #expect(await pushes.count == 1)
    }
}

private final class WorkerQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var workers: [StubWorker]
    init(_ workers: [StubWorker]) { self.workers = workers }
    func next() -> StubWorker { lock.withLock { workers.removeFirst() } }
}

private actor PushCounter {
    private(set) var count = 0
    func bump() { count += 1 }
}
