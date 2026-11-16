import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import PercolatorProtocol
import Testing
@testable import PercolatorCore

actor RecordingAttacher: SimulatorAttaching {
    struct Item: Sendable {
        let data: Data
        let name: String
        let mimeType: String
        let agent: AgentID
    }
    static let fixedInfo = AttachmentInfo(id: AttachmentID(hashing: Data("fixed".utf8)), name: "Simulator.png", kind: .image,
                                          mimeType: "image/png", size: 5)
    nonisolated var fixedID: AttachmentID { Self.fixedInfo.id }
    /// Ingests past this many throw (#271: a failed resized copy).
    var failsAfter = Int.max
    func failing(after count: Int) { failsAfter = count }
    private(set) var ingested: [Item] = []
    func ingest(data: Data, name: String, mimeType: String, agent: AgentID) async throws -> AttachmentInfo {
        ingested.append(Item(data: data, name: name, mimeType: mimeType, agent: agent))
        if ingested.count > failsAfter { throw ProtocolError(code: .attachmentTooLarge, message: "full") }
        return Self.fixedInfo
    }
}

final class FactoryCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite(.timeLimit(.minutes(1))) struct SimulatorServiceTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])

    private func make(simctl: FakeSimctl = FakeSimctl(responses: []), worker: StubWorker = StubWorker(),
                      attach: RecordingAttacher = RecordingAttacher(),
                      cache: ScreenshotCache = ScreenshotCache()) -> SimulatorService {
        SimulatorService(simctl: simctl, workerFactory: { _ in worker }, attachments: attach,
                         validator: SimulatorProvider.validateLoose, screenshotCache: cache)
    }

    private func device(_ udid: String = "A1") -> SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: udid) }

    private func batch(_ seq: UInt64, _ x: Double, y: Double = 0.5, pointer: Int = 0, count: Int = 1) -> SimulatorInputParams {
        SimulatorInputParams(sessionID: session, udid: "A1", seq: seq,
                             events: Array(repeating: SimulatorTouch(phase: .down, x: x, y: y, pointer: pointer), count: count))
    }

    @Test func attachStartsAWorkerAndDetachStopsIt() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        #expect(await service.isAttached("A1"))
        try await service.detach(device())
        #expect(await service.isAttached("A1") == false)
        #expect(await worker.stopped)
    }

    @Test func attachRunsHelloAndStoresCapabilities() async throws {
        let service = make(worker: StubWorker(capabilities: ["framebuffer"]))
        try await service.attach(device())
        #expect(await service.capabilities(udid: "A1") == ["framebuffer"])
    }

    @Test func capabilitiesFollowTheWorkerAfterARelaunch() async throws {
        let worker = StubWorker(capabilities: ["framebuffer"])
        let service = make(worker: worker)
        try await service.attach(device())
        await worker.setCapabilities(["framebuffer", "hid"]) // the worker crashed, relaunched and re-helloed
        #expect(await service.capabilities(udid: "A1") == ["framebuffer", "hid"])
    }

    @Test func capabilitiesOfAWorkerThatCannotAnswerAreEmpty() async throws {
        let worker = StubWorker(capabilities: ["framebuffer"])
        let service = make(worker: worker)
        try await service.attach(device())
        await worker.setFailingHello()
        #expect(await service.capabilities(udid: "A1").isEmpty)
    }

    /// Starts an attach that parks in the worker's hello and returns once it is parked.
    private func parkedAttach(_ service: SimulatorService, _ worker: StubWorker) async -> Task<Void, any Error> {
        let task = Task { try await service.attach(device()) }
        await worker.waitUntilHelloHeld()
        return task
    }

    @Test func detachDuringHelloAbortsTheAttach() async throws {
        let worker = StubWorker(holdCapabilities: true)
        let service = make(worker: worker)
        let attach = await parkedAttach(service, worker)
        try await service.detach(device())
        await worker.releaseCapabilities()
        await #expect(throws: ProtocolError.self) { try await attach.value }
        #expect(await service.isAttached("A1") == false)
        #expect(await service.capabilities(udid: "A1").isEmpty)
        #expect(await worker.stopped)
    }

    @Test func shutdownDuringHelloLeavesNothingAttached() async throws {
        let worker = StubWorker(holdCapabilities: true)
        let service = make(worker: worker)
        let attach = await parkedAttach(service, worker)
        try await service.shutdown(device())
        await worker.releaseCapabilities()
        await #expect(throws: ProtocolError.self) { try await attach.value }
        #expect(await service.isAttached("A1") == false)
        #expect(await worker.stopped)
    }

    @Test func shutdownAllDuringHelloThrowsAndRegistersNothing() async throws {
        let worker = StubWorker(holdCapabilities: true)
        let service = make(worker: worker)
        let attach = await parkedAttach(service, worker)
        await service.shutdownAll()
        await worker.releaseCapabilities()
        await #expect(throws: ProtocolError.self) { try await attach.value }
        #expect(await service.isAttached("A1") == false)
        #expect(await worker.stopped)
    }

    @Test func concurrentAttachesOfOneUdidShareOneWorker() async throws {
        let worker = StubWorker(holdCapabilities: true, capabilities: ["framebuffer"])
        let calls = FactoryCalls()
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in calls.bump(); return worker },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        let first = await parkedAttach(service, worker)
        let second = Task { try await service.attach(device()) }
        for _ in 0..<50 { await Task.yield() }
        await worker.releaseCapabilities()
        try await first.value
        try await second.value
        #expect(calls.value == 1)
        #expect(await service.isAttached("A1"))
        #expect(await service.capabilities(udid: "A1") == ["framebuffer"])
        #expect(await worker.stopped == false)
    }

    @Test func attachFailsCleanlyWhenHelloFails() async {
        let worker = StubWorker(helloFails: true)
        let service = make(worker: worker)
        await #expect(throws: (any Error).self) { try await service.attach(device()) }
        #expect(await service.isAttached("A1") == false)
        #expect(await service.capabilities(udid: "A1").isEmpty)
        #expect(await worker.stopped)
    }

    @Test func detachClearsCapabilities() async throws {
        let service = make(worker: StubWorker(capabilities: ["framebuffer"]))
        try await service.attach(device())
        try await service.detach(device())
        #expect(await service.capabilities(udid: "A1").isEmpty)
    }

    @Test func recoverReachesAFusedWorker() async throws {
        let worker = StubWorker(fused: true)
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.recover(device(), connection: nil)
        #expect(await worker.recoverCalls == 1)
        #expect(await worker.status == .running)
    }

    @Test func recoverOnAnUnavailableWorkerKeepsItAttached() async throws {
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in UnavailableWorker() },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        try await service.attach(device())
        #expect(await service.capabilities(udid: "A1").isEmpty)
        try await service.recover(device(), connection: nil)
        #expect(await service.isAttached("A1"))
    }

    @Test func productionValidatorRejectsShortIDs() async {
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in StubWorker() },
                                       attachments: RecordingAttacher())
        await #expect(throws: ProtocolError.self) { try await service.attach(device("A1")) }
        #expect(await service.isAttached("A1") == false)
    }

    @Test func productionValidatorAcceptsAUUID() async throws {
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in StubWorker() },
                                       attachments: RecordingAttacher())
        let udid = "3F2504E0-4F89-11D3-9A0C-0305E82C3301"
        try await service.attach(device(udid))
        #expect(await service.isAttached(udid))
    }

    @Test func inputDropsStaleBatchesAndAppliesInOrder() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.input(batch(2, 0.2))
        try await service.input(batch(1, 0.9)) // stale: dropped
        try await service.input(batch(2, 0.8)) // equal: dropped
        try await service.input(batch(3, 0.3))
        let requests = await worker.requests.filter { $0.op == "touch" }
        #expect(requests.compactMap { $0.args["x"] } == ["0.200000", "0.300000"])
        #expect(requests[0].args == ["phase": "down", "x": "0.200000", "y": "0.500000", "pointer": "0"])
    }

    @Test func concurrentBatchesDoNotInterleave() async throws {
        let worker = StubWorker(holdFirstTouch: true)
        let service = make(worker: worker)
        try await service.attach(device())
        // Batch 1 is provably running (suspended inside the worker) before batch 2 is sent, so batch 2 queues behind it.
        let first = Task { try await service.input(batch(1, 0.1, count: 5)) }
        await worker.waitUntilHeld()
        let second = Task { try await service.input(batch(2, 0.2, count: 5)) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while await service.pendingInputBatches(udid: "A1") < 2 {
            if ContinuousClock.now >= deadline { Issue.record("batch 2 never queued"); break }
            await Task.yield()
        }
        await worker.release()
        try await first.value
        try await second.value
        let xs = await worker.requests.compactMap { $0.args["x"] }
        #expect(xs == Array(repeating: "0.100000", count: 5) + Array(repeating: "0.200000", count: 5))
    }

    @Test func smallCoordinatesNeverUseExponentForm() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.input(batch(1, 0.00001, y: 1e-7))
        let args = try #require(await worker.requests.first?.args)
        #expect(args["x"] == "0.000010" && args["y"] == "0.000000")
    }

    @Test func failedDownStillSendsUpAndDoesNotPoisonTheChain() async throws {
        let worker = StubWorker(failingPhases: ["down"])
        let service = make(worker: worker)
        try await service.attach(device())
        let events = [SimulatorTouch(phase: .down, x: 0.1, y: 0.1, pointer: 0),
                      SimulatorTouch(phase: .move, x: 0.2, y: 0.2, pointer: 0),
                      SimulatorTouch(phase: .up, x: 0.3, y: 0.3, pointer: 0)]
        await #expect(throws: (any Error).self) {
            try await service.input(SimulatorInputParams(sessionID: session, udid: "A1", seq: 1, events: events))
        }
        #expect(await worker.requests.compactMap { $0.args["phase"] } == ["down", "up"])
        try await service.input(SimulatorInputParams(sessionID: session, udid: "A1", seq: 2, events: [
            SimulatorTouch(phase: .move, x: 0.4, y: 0.4, pointer: 0)]))
        #expect(await worker.requests.compactMap { $0.args["phase"] } == ["down", "up", "move"])
    }

    @Test func attachingTwiceCreatesOneWorker() async throws {
        let calls = FactoryCalls()
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in calls.bump(); return StubWorker() },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        try await service.attach(device())
        try await service.attach(device())
        #expect(calls.value == 1)
    }

    @Test func oversizedSimctlOutputIsSimulatorUnavailable() async {
        let service = make(simctl: FakeSimctl(failures: [SimctlError.outputTooLarge]))
        do {
            _ = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
            Issue.record("accepted")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable && error.message == "simctl output was too large")
        } catch { Issue.record("unexpected \(error)") }
    }

    @Test func inputRequiresAttachment() async {
        let service = make()
        await #expect(throws: ProtocolError.self) { try await service.input(batch(1, 0.5)) }
    }

    @Test func invalidEventsAreRefusedBeforeAnythingIsSent() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        let bad: [SimulatorInputParams] = [
            batch(1, 1.5), batch(1, -0.1), batch(1, .nan), batch(1, .infinity),
            batch(1, 0.5, y: 2), batch(1, 0.5, y: .nan),
            batch(1, 0.5, pointer: 10), batch(1, 0.5, pointer: -1),
            batch(1, 0.5, pointer: 1), // the worker is single-touch: refused here, not at the worker
            batch(1, 0.5, pointer: 9),
            batch(1, 0.5, count: 65)
        ]
        for params in bad {
            do {
                try await service.input(params)
                Issue.record("accepted \(params.events.first.map(String.init(describing:)) ?? "")")
            } catch let error as ProtocolError {
                #expect(error.code == .invalidRequest)
            }
        }
        #expect(await worker.requests.isEmpty)
        // A refused batch doesn't consume its seq.
        try await service.input(batch(1, 0.5, count: 64))
        #expect(await worker.requests.count == 64)
    }

    @Test func detachResetsTheSequence() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.input(batch(5, 0.5))
        try await service.detach(device())
        try await service.attach(device())
        try await service.input(batch(1, 0.4))
        #expect(await worker.requests.compactMap { $0.args["x"] } == ["0.500000", "0.400000"])
    }

    @Test func attachedWorkerServesTheControlService() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.control(SimulatorControlParams(sessionID: session, udid: "A1", setting: .reduceMotion, value: "on"))
        #expect(await worker.requests.map(\.op) == ["axSet"])
    }

    @Test func shutdownStopsTheWorkerEvenWhenSimctlFails() async throws {
        let worker = StubWorker()
        let service = make(simctl: FakeSimctl(failures: [SimctlError.failed(status: 1, message: "nope")]), worker: worker)
        try await service.attach(device())
        await #expect(throws: ProtocolError.self) { try await service.shutdown(device()) }
        #expect(await worker.stopped)
        #expect(await service.isAttached("A1") == false)
    }

    @Test func screenshotReturnsPNGWithoutAttaching() async throws {
        let simctl = FakeSimctl(responses: [Self.png])
        let attach = RecordingAttacher()
        let result = try await make(simctl: simctl, attach: attach).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
        #expect(result.png == Self.png)
        #expect(result.attachmentID == nil)
        // Xcode 27's simctl writes a file named `-` instead of stdout: the daemon names a file in a private 0700 dir.
        let target = try #require(simctl.screenshotTargets.first)
        #expect(simctl.calls == [["io", "A1", "screenshot", "--type=png", "--display=primary", target.path]])
        #expect(target.directoryMode == 0o700)
        let directory = (target.path as NSString).deletingLastPathComponent
        #expect(!FileManager.default.fileExists(atPath: directory)) // read back, then removed
        #expect(await attach.ingested.isEmpty)
    }

    /// A caller cancelled before the temp dir exists gets `CancellationError`, not a capture failure, and simctl never runs.
    @Test func aCancelledScreenshotIsACancellation() async throws {
        let simctl = FakeSimctl(responses: [Self.png])
        let service = make(simctl: simctl)
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
        }
        await #expect(throws: CancellationError.self) { try await untilCancelled(caller) }
        #expect(simctl.calls.isEmpty)
    }

    @Test func aFailedScreenshotLeavesNoTempDirectory() async throws {
        let simctl = FakeSimctl(failures: [SimctlError.timedOut])
        await #expect(throws: ProtocolError.self) {
            _ = try await make(simctl: simctl).screenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
        }
        let target = try #require(simctl.calls.first?.last)
        #expect(target.hasPrefix("/"))
        #expect(!FileManager.default.fileExists(atPath: (target as NSString).deletingLastPathComponent))
    }

    @Test func screenshotAttachCommitsToTheAgentStore() async throws {
        let attach = RecordingAttacher()
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let result = try await make(simctl: FakeSimctl(responses: [Self.png]), attach: attach).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: agent))
        #expect(result.attachmentID == attach.fixedID)
        #expect(result.attachment == RecordingAttacher.fixedInfo)
        #expect(result.attachmentID == result.attachment?.id)
        let item = try #require(await attach.ingested.first)
        #expect(item.agent == agent && item.mimeType == "image/png" && item.data == Self.png)
        #expect(item.name.wholeMatch(of: /Simulator \d{4}-\d{2}-\d{2} at \d{2}\.\d{2}\.\d{2}\.png/) != nil)
    }

    /// #271: with an `imageSize` the full capture is committed (the source) and then the resized copy (the attachment).
    @Test func anAttachWithASizeCommitsTheFullCaptureAndTheResizedCopy() async throws {
        let capture = AttachmentDeriveTests.image(3000, 2000)
        let attach = RecordingAttacher()
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let result = try await make(simctl: FakeSimctl(responses: [capture]), attach: attach).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: agent, imageSize: .small))
        let items = await attach.ingested
        #expect(items.count == 2)
        #expect(items.first?.data == capture)
        let resized = try #require(items.last)
        #expect(ImageResizer.probe(.data(resized.data)) == ImageResizer.Probe(width: 1024, height: 683, resizable: true))
        #expect(resized.name == items.first?.name && resized.mimeType == "image/png")
        #expect(result.attachment == RecordingAttacher.fixedInfo && result.attachmentSource == RecordingAttacher.fixedInfo)
    }

    @Test func aFailedResizedCopyLeavesTheFullCaptureAttached() async throws {
        let attach = RecordingAttacher()
        await attach.failing(after: 1)
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let result = try await make(simctl: FakeSimctl(responses: [AttachmentDeriveTests.image(3000, 2000)]), attach: attach).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: agent, imageSize: .small))
        #expect(await attach.ingested.count == 2)
        #expect(result.attachment == RecordingAttacher.fixedInfo && result.attachmentSource == result.attachment)
    }

    @Test func aSizeThatChangesNothingCommitsOnceAndNamesItTheSource() async throws {
        let attach = RecordingAttacher()
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let result = try await make(simctl: FakeSimctl(responses: [Self.png]), attach: attach).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: agent, imageSize: .large))
        #expect(await attach.ingested.count == 1)
        #expect(result.attachmentSource == result.attachment && result.attachment != nil)
        let plain = try await make(simctl: FakeSimctl(responses: [Self.png]), attach: attach).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: agent))
        #expect(plain.attachmentSource == nil)
    }

    @Test func nonPNGOutputIsRefused() async {
        for output in [Data(), Data("not a png at all".utf8)] {
            let service = make(simctl: FakeSimctl(responses: [output]))
            do {
                _ = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
                Issue.record("accepted")
            } catch let error as ProtocolError {
                #expect(error.code == .simulatorUnavailable)
            } catch { Issue.record("unexpected \(error)") }
        }
    }

    @Test func screenshotFailureIsSimulatorUnavailable() async {
        let service = make(simctl: FakeSimctl(failures: [SimctlError.timedOut]))
        do {
            _ = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
            Issue.record("accepted")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
        } catch { Issue.record("unexpected \(error)") }
    }

    @Test func badUDIDIsRefused() async {
        let service = make()
        await #expect(throws: ProtocolError.self) {
            _ = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: "--evil", attachTo: nil))
        }
    }

    @Test func shutdownAllStopsEveryWorker() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        await service.shutdownAll()
        #expect(await worker.stopped)
        #expect(await service.isAttached("A1") == false)
    }

    @Test func attachAfterShutdownAllThrowsAndInsertsNothing() async throws {
        let service = make()
        await service.shutdownAll()
        do {
            try await service.attach(device())
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
        }
        #expect(await service.isAttached("A1") == false)
    }

    /// An opaque 1700x1700 PNG of incompressible noise: ~8.7 MB, just over the 8 MiB inline cap (as small as that allows:
    /// building it and the daemon's re-encode are the ImageIO work that timed out a coverage run, #610), under simctl's
    /// 16 MiB output cap.
    static func noisyPNG(side: Int = 1700) throws -> Data {
        // Two opaque pixels per step through a raw buffer, not one checked, instrumented step per byte (#610).
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for i in 0 ..< words.count {
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                words[i] = state | 0xFF00_0000_FF00_0000
            }
        }
        let image = try #require(pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        })
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return out as Data
    }

    /// Built once per process on a thread of its own: it costs seconds of CPU. As a plain `static let` the first caller
    /// built it on its cooperative thread and every concurrent caller blocked another one in `dispatch_once` (6 of the
    /// pool's 18 in a whole Core run, #588).
    private static let noisyFixture: Task<Data, any Error> = {
        let executor = ThreadTaskExecutor()
        return Task(executorPreference: executor) {
            defer { executor.shutdown() }
            return try noisyPNG()
        }
    }()

    /// The noise PNG. Callers suspend while it is built; a caller's cancellation (its time limit) ends only its
    /// own wait, never the shared build.
    static func noisy() async throws -> Data { try await awaitFixture(noisyFixture) }

    /// `build`'s data; a caller's cancellation ends only its own wait, never `build`.
    static func awaitFixture(_ build: Task<Data, any Error>) async throws -> Data {
        guard let result = await untilCancelled({ await build.result }) else { throw CancellationError() }
        return try result.get()
    }

    /// A fresh cache removed (awaited) when `body` ends, so no `percolator-sim-full-*` directory outlives the test.
    private func withCache(_ body: (ScreenshotCache) async throws -> Void) async throws {
        let cache = ScreenshotCache()
        do { try await body(cache) } catch { await cache.removeAll(); throw error }
        await cache.removeAll()
    }

    /// A build of its own, held until the test releases it: the shared `noisyFixture` may already be built by another
    /// test, and then a cancelled wait races its result (#727).
    @Test(.timeLimit(.minutes(1))) func aCancelledWaitForAFixtureBuildLeavesTheBuildRunning() async throws {
        let (release, releaseBuild) = AsyncStream<Never>.makeStream()
        let build = Task<Data, any Error> {
            for await _ in release {}
            try Task.checkCancellation()
            return Data([1, 2, 3])
        }
        defer { build.cancel() }
        let cancelled = Task { try await Self.awaitFixture(build) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(!build.isCancelled)
        releaseBuild.finish()
        #expect(try await Self.awaitFixture(build) == Data([1, 2, 3]))
    }

    @Test(.timeLimit(.minutes(1))) func anOversizedScreenshotIsDownscaledInlineButStoredInFull() async throws {
        let original = try await Self.noisy()
        #expect(original.count > Int(AttachmentLimits.maxReadBytes))
        let attach = RecordingAttacher()
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        try await withCache { cache in
        let result = try await make(simctl: FakeSimctl(responses: [original]), attach: attach, cache: cache).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: agent))
        #expect(result.png.count <= Int(AttachmentLimits.maxReadBytes))
        #expect(result.png.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        let source = try #require(CGImageSourceCreateWithData(result.png as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        #expect(CGImageSourceGetCount(source) == 1)
        let item = try #require(await attach.ingested.first)
        #expect(item.data == original)
        #expect(result.attachmentID == attach.fixedID)
        }
    }

    @Test func aScreenshotWithinTheCapIsReturnedUntouched() async throws {
        let result = try await make(simctl: FakeSimctl(responses: [Self.png])).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
        #expect(result.png == Self.png)
    }

    @Test(.timeLimit(.minutes(1))) func anOversizedCaptureIsKeptInFullForChunkedReads() async throws {
        let original = try await Self.noisy()
        try await withCache { cache in
            let service = make(simctl: FakeSimctl(responses: [original]), cache: cache)
            let result = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
            let full = try #require(result.full)
            #expect(full.size == original.count)
            #expect(try Data(contentsOf: URL(filePath: full.path)) == original)
            #expect(result.png.count <= Int(AttachmentLimits.maxReadBytes))
            let chunk = try await service.screenshotRead(
                SimulatorScreenshotReadParams(sessionID: session, udid: "A1", id: full.id, offset: 0, length: 16))
            #expect(chunk.data == original.prefix(16))
            #expect(chunk.total == original.count)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aToolScopedCaptureIsNotKeptInTheCache() async throws {
        let original = try await Self.noisy()
        try await withCache { cache in
            let service = make(simctl: FakeSimctl(responses: [original, original]), cache: cache)
            let params = SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil)
            let tool = try await service.screenshot(params, keepsFullCapture: false)
            #expect(tool.full == nil)
            #expect(tool.png.count <= Int(AttachmentLimits.maxReadBytes))
            #expect(await cache.entryCount == 0)
            let user = try await service.screenshot(params)
            #expect(user.full != nil)
            #expect(await cache.entryCount == 1)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aCaptureWithinTheCapHasNoFullAndCachesNothing() async throws {
        let cache = ScreenshotCache()
        let result = try await make(simctl: FakeSimctl(responses: [Self.png]), cache: cache).screenshot(
            SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
        #expect(result.full == nil)
        #expect(await cache.entryCount == 0)
    }

    @Test(.timeLimit(.minutes(1))) func aFailedCaptureLeavesNoCacheEntry() async throws {
        let cache = ScreenshotCache()
        let service = make(simctl: FakeSimctl(failures: [SimctlError.timedOut]), cache: cache)
        await #expect(throws: (any Error).self) {
            _ = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
        }
        #expect(await cache.entryCount == 0)
    }

    @Test(.timeLimit(.minutes(1))) func shutdownAllEmptiesTheScreenshotCache() async throws {
        let png = try await Self.noisy()
        try await withCache { cache in
            let service = make(simctl: FakeSimctl(responses: [png]), cache: cache)
            let result = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil))
            let full = try #require(result.full)
            await service.shutdownAll()
            #expect(await cache.entryCount == 0)
            #expect(FileManager.default.fileExists(atPath: full.path) == false)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aScreenshotReadChecksTheDeviceIdAndTheCachedOwner() async throws {
        let png = try await Self.noisy()
        try await withCache { cache in
            let service = make(simctl: FakeSimctl(responses: [png]), cache: cache)
            let full = try #require(try await service.screenshot(
                SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil)).full)
            await #expect(throws: ProtocolError.self) {
                _ = try await service.screenshotRead(SimulatorScreenshotReadParams(sessionID: session, udid: "-bad", id: full.id, offset: 0, length: 1))
            }
            await #expect(throws: ProtocolError.self) {
                _ = try await service.screenshotRead(SimulatorScreenshotReadParams(sessionID: session, udid: "B2", id: full.id, offset: 0, length: 1))
            }
        }
    }
}
