import Foundation
import Synchronization
import Testing
@testable import PercolatorSimWorkerKit

/// Scripted device: the cover is lit for the first `swapAfter` looks (brightness of every screen), the inner one after
/// (`swapAfter` 0 or less: inner from the first look; default: never swaps). Records every call in order.
private final class ScriptedScreens: FoldScreenProviding, @unchecked Sendable {
    let screenList: [FoldScreen]
    private let lock = NSLock()
    private var reads = 0
    private var log: [String] = []
    private let swapAfter: Int
    private let orientations: [UInt32: DeviceOrientation]

    init(screens: [FoldScreen] = [FoldCoreTests.cover, FoldCoreTests.inner], swapAfter: Int = 1_000_000,
         orientations: [UInt32: DeviceOrientation] = [1: .portrait, 3: .landscapeRight]) {
        self.screenList = screens
        self.swapAfter = swapAfter
        self.orientations = orientations
    }

    var calls: [String] { lock.withLock { log } }

    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func screens() throws -> [FoldScreen] {
        lock.withLock { log.append("screens") }
        return screenList
    }
    func brightness(of screen: FoldScreen) throws -> Double {
        lock.withLock {
            log.append("brightness")
            reads += 1
            let swapped = reads > swapAfter * screenList.count
            // Before the swap the cover is lit, after it the inner one.
            return (screen.isMain ? !swapped : swapped) ? 120 : 0
        }
    }
    func orientation(of screen: FoldScreen) -> DeviceOrientation? {
        lock.withLock { log.append("orientation") }
        return orientations[screen.id]
    }
}

/// Records every sweep; the numbered ones in `failing` (1-based) throw `error`.
private actor FakeHinge: HingeSending {
    struct Sweep: Equatable { var udid: String; var from: Double; var to: Double; var ms: Int }
    private(set) var sweeps: [Sweep] = []
    private(set) var orientations: [DeviceOrientation] = []
    private let failing: Set<Int>
    private let error: any Error

    init(failing: Set<Int> = [], error: any Error = HingeError("boom")) { self.failing = failing; self.error = error }

    func setOrientation(udid: String, _ orientation: DeviceOrientation) async throws { orientations.append(orientation) }

    func sweep(udid: String, from: Double, to: Double, ms: Int) async throws {
        sweeps.append(Sweep(udid: udid, from: from, to: to, ms: ms))
        if failing.contains(sweeps.count) { throw error }
    }
}

private func udidRequest(_ id: Int, _ op: String, _ args: [String: String] = [:]) -> WorkerRequest {
    WorkerRequest(id: id, op: op, udid: "6F1D2B3A-0000-4000-8000-000000000001", args: args)
}

private let instant = FoldTiming(poll: .zero, stableChecks: 2, limit: .milliseconds(1), sleep: { _ in })

private func table(_ provider: some FoldScreenProviding, hinge: FakeHinge = FakeHinge(), timing: FoldTiming = instant,
                   poses: (any GuestPoseReading)? = nil) -> WorkerOpTable {
    WorkerOpTable(developerDir: "/dev", loader: { nil }).withFold(provider, hinge: hinge, timing: timing, poses: poses)
}

/// The guest's pose, settable between reads.
private final class FakePoses: GuestPoseReading, @unchecked Sendable {
    private let lock = NSLock()
    private var pose: GuestPose?
    private var count = 0
    init(cover: DeviceOrientation?, inner: DeviceOrientation? = nil) { pose = GuestPose(cover: cover, inner: inner) }
    var reads: Int { lock.withLock { count } }
    func set(cover: DeviceOrientation?, inner: DeviceOrientation? = nil) { lock.withLock { pose = GuestPose(cover: cover, inner: inner) } }
    func latest() async -> GuestPose? { lock.withLock { count += 1; return pose } }
}

@Suite(.timeLimit(.minutes(1))) struct FoldOpsTests {
    @Test(arguments: [("180", "0"), ("0", "10000"), ("45.5", "600")])
    func goodArgsParse(angle: String, ms: String) throws {
        let parsed = try FoldArgs.parse(["angle": angle, "ms": ms])
        #expect(parsed.angle == Double(angle) && parsed.ms == Int(ms))
    }

    @Test func msDefaults() throws {
        #expect(try FoldArgs.parse(["angle": "90"]).ms == FoldOp.defaultMs)
    }

    @Test(arguments: ["nan", "inf", "-inf", "-1", "-0.001", "180.001", "181", "abc", "", "1e999", "0x10"])
    func badAnglesAreRefused(angle: String) {
        #expect(throws: FoldArgs.Invalid(message: "invalid angle")) { try FoldArgs.parse(["angle": angle]) }
    }

    @Test func aMissingAngleIsRefused() {
        #expect(throws: FoldArgs.Invalid(message: "invalid angle")) { try FoldArgs.parse([:]) }
    }

    @Test(arguments: ["-1", "10001", "x", "1.5", ""])
    func badMillisecondsAreRefused(ms: String) {
        #expect(throws: FoldArgs.Invalid(message: "invalid ms")) { try FoldArgs.parse(["angle": "90", "ms": ms]) }
    }

    @Test func formatIsThreeDecimals() {
        #expect(FoldArgs.format(90) == "90.000")
        #expect(FoldArgs.format(12.3456) == "12.346")
    }

    @Test func easingIsMonotoneAndLandsOnTheTarget() {
        let up = FoldEasing.steps(from: 0, to: 180, ms: 600)
        #expect(up.last?.angle == 180)
        #expect(zip(up, up.dropFirst()).allSatisfy { $0.angle <= $1.angle })
        #expect(up.last?.delayMs == 600)
        let down = FoldEasing.steps(from: 180, to: 20, ms: 300)
        #expect(zip(down, down.dropFirst()).allSatisfy { $0.angle >= $1.angle })
        #expect(down.last?.angle == 20)
    }

    @Test func zeroMillisecondsIsOneStep() {
        #expect(FoldEasing.steps(from: 0, to: 90, ms: 0).map(\.angle) == [90])
        #expect(FoldEasing.steps(from: 90, to: 90, ms: 500).last?.angle == 90)
    }

    @Test func worstCaseFitsTheDaemonBudgetShape() {
        // foldable check's look 10 s + eased sweep 10 s + one send waiting out its limit 5 s + settle 6 s + a look started
        // just before the settle ends 10 s.
        #expect(FoldOp.worstCase == .seconds(10) + .seconds(10) + .seconds(5) + .seconds(6) + .seconds(10))
        #expect(FoldOp.worstCase == .seconds(41))
        #expect(GuestHingeSender.sendLimit == .seconds(5))
    }

    // MARK: ops

    @Test func theCapabilityIsAdvertisedWithTwoScreens() async {
        let ops = table(ScriptedScreens())
        let hello = await ops.handle(WorkerRequest(id: 1, op: "hello"))
        #expect(hello.result?["capabilities"]?.split(separator: ",").contains("fold") == true)
    }

    @Test func aSingleScreenDeviceHasNoCapabilityAndNeverSendsAHingeEvent() async {
        let hinge = FakeHinge()
        let ops = table(ScriptedScreens(screens: [FoldCoreTests.cover]), hinge: hinge)
        let hello = await ops.handle(WorkerRequest(id: 1, op: "hello"))
        #expect(hello.result?["capabilities"]?.contains("fold") != true)
        let reply = await ops.handle(udidRequest(2, "fold", ["angle": "90"]))
        #expect(!reply.ok && reply.message == "fold unavailable")
        #expect(!(await ops.handle(udidRequest(3, "foldStatus"))).ok)
        #expect(await hinge.sweeps.isEmpty)
    }

    @Test func invalidArgsFailBeforeAnySideEffect() async {
        let hinge = FakeHinge()
        let provider = ScriptedScreens()
        let ops = table(provider, hinge: hinge)
        for angle in ["nan", "-1", "181", "x"] {
            let reply = await ops.handle(udidRequest(1, "fold", ["angle": angle]))
            #expect(!reply.ok && reply.message == "invalid angle")
        }
        let badMs = await ops.handle(udidRequest(2, "fold", ["angle": "90", "ms": "99999"]))
        #expect(!badMs.ok && badMs.message == "invalid ms")
        #expect(await hinge.sweeps.isEmpty)
        #expect(provider.calls.isEmpty)
        #expect(ops.fold.snapshot.hinge == nil)
    }

    @Test func foldStatusReportsTheLitScreenAndDefaultHinge() async {
        let ops = table(ScriptedScreens())   // cover lit
        let reply = await ops.handle(udidRequest(1, "foldStatus"))
        #expect(reply.result == ["angle": "0.000", "screen": "cover", "degrees": "0"])
        let inner = table(ScriptedScreens(swapAfter: -1))  // inner lit from the first read
        let innerReply = await inner.handle(udidRequest(1, "foldStatus"))
        #expect(innerReply.result == ["angle": "180.000", "screen": "inner", "degrees": "90"])
    }

    /// The fold replies' `degrees` (the daemon's picture degrees) are the lit screen's own orientation; the tracked
    /// rotation only stands in until a screen has been read.
    @Test func foldRepliesReportTheLitScreensOwnOrientation() async {
        let ops = table(ScriptedScreens())   // cover lit, portrait
        ops.orientation.value = .portraitUpsideDown
        #expect(await ops.handle(udidRequest(1, "foldStatus")).result?["degrees"] == "0")
        let inner = table(ScriptedScreens(swapAfter: -1))   // inner lit, landscapeRight
        inner.orientation.value = .portraitUpsideDown
        #expect(await inner.handle(udidRequest(1, "foldStatus")).result?["degrees"] == "90")
    }

    /// A rotate on the closed cover has nothing to wait for (its portrait-only content never turns): no looks at all.
    @Test func aRotateOnTheClosedCoverDoesNotWaitForTheScreen() async {
        let provider = ScriptedScreens()   // cover lit
        let ops = table(provider)
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        let looks = provider.calls.count
        await ops.fold.afterRotate?()
        #expect(provider.calls.count == looks)
    }

    /// A look with the cover lit starts a background read of the guest's pose (never awaited by the look).
    @Test func aLookWithTheCoverLitSeedsItsPoseFromTheGuestLog() async {
        let poses = FakePoses(cover: .landscapeLeft)
        let ops = table(ScriptedScreens(), poses: poses)   // cover lit, its own uiOrientation portrait
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        _ = await waitFor { ops.fold.snapshot.coverPose != nil }
        #expect(ops.fold.snapshot.coverPose == .landscapeLeft)
        #expect(await ops.handle(udidRequest(2, "foldStatus")).result?["degrees"] == "270")
    }

    /// The pose is set from the rotate we sent, so a folded rotate has nothing to read or wait for.
    @Test func aRotateOnTheClosedCoverNeverReadsTheGuestLog() async {
        let poses = FakePoses(cover: .portrait)
        let ops = table(ScriptedScreens(), poses: poses)
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        _ = await waitFor { poses.reads > 0 }
        let before = poses.reads
        await ops.fold.afterRotate?()
        #expect(poses.reads == before)
    }

    @Test func theInnerPoseIsStoredAndUsedWhenTheInnerScreenOrientationIsUnreadable() async {
        let poses = FakePoses(cover: .portrait, inner: .landscapeRight)
        // Inner lit from the first look; no readable orientation for the inner screen.
        let provider = ScriptedScreens(swapAfter: 0, orientations: [1: .portrait])
        let ops = table(provider, poses: poses)
        _ = await ops.handle(udidRequest(1, "foldStatus"))   // the look starts a background pose read for the inner screen too
        _ = await waitFor { ops.fold.snapshot.innerPose != nil }
        #expect(ops.fold.snapshot.innerPose == .landscapeRight)
        #expect(FoldState.shown(ops.fold.snapshot, tracked: .portrait) == .landscapeRight)
    }

    @Test func theInnerScreensOwnOrientationWinsOverTheInnerPose() async {
        let poses = FakePoses(cover: .portrait, inner: .landscapeLeft)
        let provider = ScriptedScreens(swapAfter: 0, orientations: [1: .portrait, 3: .landscapeRight])
        let ops = table(provider, poses: poses)
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        _ = await waitFor { ops.fold.snapshot.innerPose != nil }
        #expect(ops.fold.snapshot.innerPose == .landscapeLeft)   // the read landed, so the next check is not vacuous
        #expect(FoldState.shown(ops.fold.snapshot, tracked: .portrait) == .landscapeRight)
    }

    @Test func theInnerScreenIgnoresTheCoversPose() async {
        let ops = table(ScriptedScreens(swapAfter: -1), poses: FakePoses(cover: .landscapeLeft))   // inner lit, landscapeRight
        #expect(await ops.handle(udidRequest(1, "foldStatus")).result?["degrees"] == "90")
    }

    @Test func noPoseReaderMeansTheCoversOwnOrientation() async {
        let ops = table(ScriptedScreens())
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        await ops.fold.afterRotate?()
        #expect(ops.fold.snapshot.coverPose == nil)
    }

    @Test func foldSweepsTheHingeFromToAndMsThenReportsTheSettledScreen() async {
        let hinge = FakeHinge()
        // Cover lit for the first 2 looks (status), then the inner one.
        let ops = table(ScriptedScreens(swapAfter: 2), hinge: hinge)
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        let reply = await ops.handle(udidRequest(2, "fold", ["angle": "180", "ms": "300"]))
        #expect(reply.ok)
        #expect(reply.result?["angle"] == "180.000" && reply.result?["screen"] == "inner" && reply.result?["degrees"] == "90")
        #expect(await hinge.sweeps == [.init(udid: "6F1D2B3A-0000-4000-8000-000000000001", from: 0, to: 180, ms: 300)])
        #expect(ops.fold.snapshot.hinge == 180)
    }

    @Test func aFailingSendRepliesTheReasonAndReseedsTheHinge() async {
        let ops = table(ScriptedScreens(), hinge: FakeHinge(failing: [1]))
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        let reply = await ops.handle(udidRequest(2, "fold", ["angle": "90"]))
        #expect(!reply.ok && reply.message == "hinge send failed: boom")
        #expect(ops.fold.snapshot.hinge == 0)
    }

    @Test func aCancelledSweepRepliesCancelledAndForgetsTheHinge() async {
        let ops = table(ScriptedScreens(), hinge: FakeHinge(failing: [1], error: CancellationError()))
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        let reply = await ops.handle(udidRequest(2, "fold", ["angle": "90"]))
        #expect(!reply.ok && reply.message == "cancelled")
        #expect(ops.fold.snapshot.hinge == 0)
    }

    @Test func aScreenThatNeverSwapsStillRepliesAfterTheSettleLimit() async {
        let ops = table(ScriptedScreens(swapAfter: 10_000))
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        let reply = await ops.handle(udidRequest(2, "fold", ["angle": "180", "ms": "0"]))
        #expect(reply.ok && reply.result?["screen"] == "cover")
    }

    /// Refreshes themselves consume time (fake clock, sleeps free): the loop still stops at the limit.
    @Test func theSettleLimitBoundsRefreshTimeToo() async {
        let clock = FakeClock()
        let provider = ClockedScreens(clock: clock, step: .milliseconds(400))
        let timing = FoldTiming(poll: .zero, stableChecks: 2, limit: .seconds(1), sleep: { _ in }, now: { clock.now })
        let ops = table(provider, timing: timing)
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        let before = provider.calls.filter { $0 == "screens" }.count
        let reply = await ops.handle(udidRequest(2, "fold", ["angle": "180", "ms": "0"]))
        let looks = provider.calls.filter { $0 == "screens" }.count - before
        #expect(reply.ok)
        // Looks at t = 0, 0.4, 0.8 s; the next check is at 1.2 s > 1 s.
        #expect(looks == 3)
    }

    @Test func rotateOnAFoldableReportsTheLitScreensOrientation() async {
        let provider = RecordingRotateProvider()
        let ops = table(ScriptedScreens(swapAfter: -1)).withHID(provider)
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        let reply = await ops.handle(udidRequest(2, "rotate", ["direction": "left"]))
        // Tracked turn left = landscapeLeft (270); the inner screen reports landscapeRight (90).
        #expect(reply.result?["degrees"] == "90")
        #expect(reply.result?["deviceDegrees"] == "270")
    }

    /// The lit screen's own turn never leaks into the tracked device rotation (the daemon re-applies only `deviceDegrees`).
    @Test func orientationSetOnAFoldableReportsTheTrackedDeviceRotationApart() async {
        let ops = table(ScriptedScreens(swapAfter: -1)).withHID(RecordingRotateProvider())
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        let reply = await ops.handle(udidRequest(2, "orientationSet", ["value": "portrait"]))
        #expect(reply.result?["degrees"] == "90" && reply.result?["deviceDegrees"] == "0")
    }

    /// A sweep that stops mid-ease leaves the hinge unknown: the next fold eases from the lit screen's default, never
    /// from the angle the failed one started at.
    @Test func aFailedEaseResetsTheHingeFromTheLitScreen() async {
        let hinge = FakeHinge(failing: [2])
        let ops = table(ScriptedScreens(), hinge: hinge)
        _ = await ops.handle(udidRequest(1, "foldStatus"))  // cover lit: hinge 0
        #expect(await ops.handle(udidRequest(2, "fold", ["angle": "45", "ms": "0"])).ok)
        #expect(ops.fold.snapshot.hinge == 45)
        let failed = await ops.handle(udidRequest(3, "fold", ["angle": "180", "ms": "0"]))
        #expect(!failed.ok)
        #expect(ops.fold.snapshot.hinge == 0)
        #expect(await ops.handle(udidRequest(4, "fold", ["angle": "90", "ms": "0"])).ok)
        let sweeps = await hinge.sweeps
        #expect(sweeps.last == .init(udid: "6F1D2B3A-0000-4000-8000-000000000001", from: 0, to: 90, ms: 0))
    }

    /// A hung CoreSimulator lookup never holds a look (and so `hello`) past `lookLimit`.
    @Test func aHungLookCountsAsNoneAfterTheLookLimit() async {
        let timing = FoldTiming(poll: .zero, stableChecks: 2, limit: .milliseconds(1), sleep: { _ in },
                                lookLimit: .milliseconds(50))
        let screens = HangingScreens()
        defer { screens.release() }
        let ops = table(screens, timing: timing)
        let start = ContinuousClock.now
        let hello = await ops.handle(WorkerRequest(id: 1, op: "hello"))
        #expect(hello.ok && hello.result?["capabilities"]?.contains("fold") != true)
        let status = await ops.handle(udidRequest(2, "foldStatus"))
        #expect(!status.ok && status.message == "fold unavailable")
        #expect(ContinuousClock.now - start < TestTiming.prompt)
    }

    /// Every look (status, fold settle, after-rotate) enumerates the screens before sampling any brightness or orientation.
    @Test func everyLookReadsTheScreensBeforeSampling() async {
        let screens = ScriptedScreens(swapAfter: 2)
        let ops = table(screens).withHID(RecordingRotateProvider())
        _ = await ops.handle(udidRequest(1, "foldStatus"))
        _ = await ops.handle(udidRequest(2, "fold", ["angle": "180", "ms": "0"]))
        _ = await ops.handle(udidRequest(3, "rotate", ["direction": "right"]))
        let calls = screens.calls
        #expect(calls.first == "screens")
        let looks = calls.split(separator: "screens", omittingEmptySubsequences: false).dropFirst()
        #expect(looks.count >= 6)
        #expect(looks.allSatisfy { Array($0) == ["brightness", "brightness", "orientation"] })
    }
}

/// Two screens whose enumeration blocks until `release()` (a hung CoreSimulator lookup).
private final class HangingScreens: FoldScreenProviding, Sendable {
    private let released = Mutex(false)
    /// Ends every hung enumeration, so no look's GCD thread outlives the test.
    func release() { released.withLock { $0 = true } }
    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    /// Hangs (on the look's own GCD thread) until released: a look not cut at `lookLimit` hangs the test to its time limit.
    func screens() throws -> [FoldScreen] {
        while !released.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
        return [FoldCoreTests.cover, FoldCoreTests.inner]
    }
    func brightness(of screen: FoldScreen) throws -> Double { 120 }
    func orientation(of screen: FoldScreen) -> DeviceOrientation? { .portrait }
}

private struct RecordingRotateProvider: HIDTransportProvider {
    func isHIDAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func isRotationAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func makeTransport(udid: String, developerDir: String) async throws -> any HIDTransport { Sink() }
    private struct Sink: HIDTransport {
        func submit(_ event: HIDEvent, ticket: HIDTicket, done: @escaping @Sendable (HIDError?) -> Void) {
            if ticket.claim() { done(nil) }
        }
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var elapsed = Duration.zero
    var now: ContinuousClock.Instant { lock.withLock { origin + elapsed } }
    func advance(_ by: Duration) { lock.withLock { elapsed += by } }
}

/// Never swaps (cover always lit); every `screens()` look takes `step` on the fake clock.
private final class ClockedScreens: FoldScreenProviding, @unchecked Sendable {
    private let inner: ScriptedScreens
    private let clock: FakeClock
    private let step: Duration
    init(clock: FakeClock, step: Duration) { inner = ScriptedScreens(); self.clock = clock; self.step = step }
    var calls: [String] { inner.calls }
    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func screens() throws -> [FoldScreen] {
        clock.advance(step)
        return try inner.screens()
    }
    func brightness(of screen: FoldScreen) throws -> Double { try inner.brightness(of: screen) }
    func orientation(of screen: FoldScreen) -> DeviceOrientation? { inner.orientation(of: screen) }
}
