import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private let cover = FoldScreen(id: 1, width: 1398, height: 2034, isMain: true)
private let inner = FoldScreen(id: 3, width: 2007, height: 2853, isMain: false)

/// A device whose lit screen and screen orientations the test changes between looks (as Device Hub would).
private final class MovingScreens: FoldScreenProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var innerLit = false
    private var orientations: [UInt32: DeviceOrientation] = [1: .portrait, 3: .portrait]
    private let single: Bool

    init(single: Bool = false) { self.single = single }

    func setInnerLit(_ value: Bool) { lock.withLock { innerLit = value } }
    func setOrientation(_ value: DeviceOrientation?, of id: UInt32) { lock.withLock { orientations[id] = value } }

    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func screens() throws -> [FoldScreen] { single ? [cover] : [cover, inner] }
    func brightness(of screen: FoldScreen) throws -> Double { lock.withLock { screen.isMain != innerLit ? 120 : 0 } }
    func orientation(of screen: FoldScreen) -> DeviceOrientation? { lock.withLock { orientations[screen.id] } }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [WorkerPoseEvent] = []
    func add(_ event: WorkerPoseEvent) { lock.withLock { items.append(event) } }
    var all: [WorkerPoseEvent] { lock.withLock { items } }
}

private final class Poses: GuestPoseReading, @unchecked Sendable {
    private let lock = NSLock()
    private var pose: GuestPose?
    init(_ pose: GuestPose?) { self.pose = pose }
    func set(_ pose: GuestPose?) { lock.withLock { self.pose = pose } }
    func latest() async -> GuestPose? { lock.withLock { pose } }
}

private let instant = FoldTiming(poll: .zero, stableChecks: 2, limit: .milliseconds(1), sleep: { _ in })

private struct Rig {
    let screens: MovingScreens
    let state = FoldState()
    let events = Events()
    let tracker: FoldScreenTracker

    init(single: Bool = false, poses: (any GuestPoseReading)? = nil) {
        screens = MovingScreens(single: single)
        tracker = FoldScreenTracker(provider: screens, state: state, timing: instant, poses: poses)
        let events = events
        state.poseSink = { events.add($0) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct FoldPoseEventTests {
    @Test func theFirstLookSeedsWithoutAnEvent() async {
        let rig = Rig()
        await rig.tracker.refresh()
        #expect(rig.events.all.isEmpty)
    }

    @Test func anExternalFoldEmitsOnceAndRepeatedLooksDoNot() async {
        let rig = Rig()
        rig.screens.setOrientation(.landscapeRight, of: 3)
        await rig.tracker.refresh()                       // cover lit: seed
        rig.screens.setInnerLit(true)
        await rig.tracker.refresh()
        await rig.tracker.refresh()
        await rig.tracker.refresh()
        #expect(rig.events.all == [WorkerPoseEvent(degrees: DeviceOrientation.landscapeRight.degrees, screen: "inner", angle: 180)])
    }

    @Test func anExternalFoldBackReseedsTheHingeFromTheLitScreen() async {
        let rig = Rig()
        rig.screens.setInnerLit(true)
        await rig.tracker.refresh()                       // inner lit: seed, hinge 180
        rig.screens.setInnerLit(false)
        await rig.tracker.refresh()
        #expect(rig.events.all == [WorkerPoseEvent(degrees: 0, screen: "cover", angle: 0)])
        #expect(rig.state.snapshot.hinge == 0)
    }

    @Test func aRotationOfTheLitScreenEmits() async {
        let rig = Rig()
        await rig.tracker.refresh()
        rig.screens.setOrientation(.landscapeLeft, of: 1)
        await rig.tracker.refresh()
        #expect(rig.events.all == [WorkerPoseEvent(degrees: DeviceOrientation.landscapeLeft.degrees, screen: "cover", angle: 0)])
    }

    @Test func aChangeOfTheUnlitScreenEmitsNothing() async {
        let rig = Rig()
        await rig.tracker.refresh()
        rig.screens.setOrientation(.landscapeLeft, of: 3)
        await rig.tracker.refresh()
        #expect(rig.events.all.isEmpty)
    }

    @Test func anOwnOpIsNotEchoedBeforeDuringOrAfter() async {
        let rig = Rig()
        await rig.tracker.refresh()
        await rig.state.performingOwnOp {
            rig.screens.setInnerLit(true)
            rig.screens.setOrientation(.landscapeRight, of: 3)
            await rig.tracker.refresh()
            #expect(rig.state.inOwnOp)
        }
        #expect(rig.state.snapshot.hinge == 0)            // an own op's settle keeps the hinge it set
        await rig.tracker.refresh()                       // the next tick sees what the op's reply already carried
        #expect(rig.events.all.isEmpty)
        rig.screens.setOrientation(.portraitUpsideDown, of: 3)
        await rig.tracker.refresh()
        #expect(rig.events.all.count == 1)                // a later outside change still emits
    }

    @Test func nestedOwnOpsEndTogether() async {
        let rig = Rig()
        await rig.tracker.refresh()
        await rig.state.performingOwnOp {
            await rig.state.performingOwnOp { rig.screens.setInnerLit(true) }
            await rig.tracker.refresh()                   // still inside the outer op
        }
        await rig.tracker.refresh()
        #expect(rig.events.all.isEmpty)
        #expect(!rig.state.inOwnOp)
    }

    @Test func aSingleScreenDeviceNeverEmits() async {
        let rig = Rig(single: true)
        #expect(await rig.tracker.refresh() == nil)
        rig.state.publishPoseChange()
        #expect(rig.events.all.isEmpty)
    }

    @Test func noSinkIsFine() async {
        let rig = Rig()
        rig.state.poseSink = nil
        await rig.tracker.refresh()
        rig.screens.setInnerLit(true)
        await rig.tracker.refresh()                       // must not crash; the pose is still recorded
        rig.screens.setInnerLit(false)
        let events = Events()
        rig.state.poseSink = { events.add($0) }
        await rig.tracker.refresh()
        #expect(events.all.count == 1)
    }

    @Test func aGuestPoseReadThatTurnsTheCoverEmits() async {
        let poses = Poses(GuestPose(cover: .portrait, inner: nil))
        let rig = Rig(poses: poses)
        await rig.tracker.refresh()
        await rig.tracker.readPose()
        poses.set(GuestPose(cover: .landscapeLeft, inner: nil))
        await rig.tracker.readPose()
        #expect(rig.events.all.last == WorkerPoseEvent(degrees: DeviceOrientation.landscapeLeft.degrees, screen: "cover", angle: 0))
        let count = rig.events.all.count
        await rig.tracker.readPose()                      // the same pose again: de-duplicated
        #expect(rig.events.all.count == count)
    }

    @Test func aReadThatStartedInsideOurRotatesHoldEmitsNothing() async {
        let poses = Poses(GuestPose(cover: .portrait, inner: nil))
        let rig = Rig(poses: poses)
        await rig.tracker.refresh()
        await rig.tracker.readPose()
        await rig.state.performingOwnOp { rig.state.coverRotated(to: .landscapeRight) }
        poses.set(GuestPose(cover: .portrait, inner: nil))    // the stale pose the guest still logs
        await rig.tracker.readPose()
        #expect(rig.events.all.isEmpty)
    }

    @Test func theInnerPoseTurnsTheInnerPictureWhenItsOrientationIsUnreadable() async {
        let poses = Poses(GuestPose(cover: nil, inner: .portrait))
        let rig = Rig(poses: poses)
        rig.screens.setInnerLit(true)
        rig.screens.setOrientation(nil, of: 3)
        await rig.tracker.refresh()
        await rig.tracker.readPose()
        poses.set(GuestPose(cover: nil, inner: .landscapeRight))
        await rig.tracker.readPose()
        #expect(rig.events.all.last?.degrees == DeviceOrientation.landscapeRight.degrees)
        #expect(rig.events.all.last?.screen == "inner")
    }

    @Test func theEventAngleIsRoundedToThreeDecimals() {
        var snapshot = FoldState.Snapshot()
        snapshot.screens = [cover, inner]
        snapshot.lit = inner
        snapshot.hinge = 123.45678
        #expect(FoldState.pose(snapshot, tracked: .portrait)?.angle == 123.457)
    }
}

@Suite(.timeLimit(.minutes(1))) struct FoldPoseEventPublishingTests {
    /// Two publishers racing (a look and a pose read): the one that changed the pose first must also send first, so the
    /// last event a client sees is the pose the worker holds.
    @Test func concurrentPublishersEmitInTheOrderThePoseChanged() {
        let rig = Rig()
        Self.seed(rig.state)
        let events = Events()
        let first = OnceGate()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        rig.state.poseSink = { event in
            if first.claim() {
                entered.signal()
                _ = release.wait(timeout: .now() + 0.3)   // a slow first sink: the second publisher runs meanwhile
            }
            events.add(event)
        }
        let state = rig.state
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            state.update { $0.orientation = .landscapeLeft }
            state.publishPoseChange()
        }
        _ = entered.wait(timeout: .now() + 5)
        DispatchQueue.global().async(group: group) {
            state.update { $0.orientation = .landscapeRight }
            state.publishPoseChange()
        }
        group.wait()
        #expect(events.all.map(\.degrees) == [DeviceOrientation.landscapeLeft.degrees, DeviceOrientation.landscapeRight.degrees])
        #expect(events.all.last == state.recordedPose)
    }

    private static func seed(_ state: FoldState) {
        state.update { $0.screens = [cover, inner]; $0.lit = cover; $0.orientation = .portrait }
        state.publishPoseChange()                         // the first pose only seeds
    }

    @Test func manyConcurrentPublishersEndOnTheRecordedPose() {
        let rig = Rig()
        Self.seed(rig.state)
        let state = rig.state
        let orientations: [DeviceOrientation] = [.portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight]
        let group = DispatchGroup()
        for worker in 0..<4 {
            DispatchQueue.global().async(group: group) {
                for step in 0..<200 {
                    state.update { $0.orientation = orientations[(worker + step) % orientations.count] }
                    state.publishPoseChange()
                }
            }
        }
        group.wait()
        state.publishPoseChange()                         // settle on the final snapshot
        let events = rig.events.all
        #expect(events.last == state.recordedPose)
        #expect(zip(events, events.dropFirst()).allSatisfy { $0 != $1 })   // each event changed the pose
    }
}

// MARK: - Own-op wiring through the registered op handlers

private struct NullHIDProvider: HIDTransportProvider {
    func isHIDAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func isRotationAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func makeTransport(udid: String, developerDir: String) async throws -> any HIDTransport { Sink() }
    private struct Sink: HIDTransport {
        func submit(_ event: HIDEvent, ticket: HIDTicket, done: @escaping @Sendable (HIDError?) -> Void) {
            if ticket.claim() { done(nil) }
        }
    }
}

/// A hinge whose sends move the (fake) device the way the guest would: a sweep lights a screen, a rotate turns the inner one.
private struct DeviceHinge: HingeSending {
    let screens: MovingScreens
    func sweep(udid: String, from: Double, to: Double, ms: Int) async throws { screens.setInnerLit(to > 90) }
    func setOrientation(udid: String, _ orientation: DeviceOrientation) async throws {
        screens.setOrientation(orientation, of: 3)
    }
}

private struct OpsRig {
    let screens = MovingScreens()
    let events = Events()
    let table: WorkerOpTable

    init(innerLit: Bool = true) {
        screens.setInnerLit(innerLit)
        table = WorkerOpTable(developerDir: "/dev", loader: { nil })
            .withFold(screens, hinge: DeviceHinge(screens: screens), timing: instant)
            .withHID(NullHIDProvider())
        let events = events
        table.fold.poseSink = { events.add($0) }
    }

    func call(_ op: String, _ args: [String: String] = [:]) async -> WorkerReply {
        await table.handle(WorkerRequest(id: 1, op: op, udid: "U", args: args))
    }

    /// Seeds the pose (a status look), then runs `op` while the device changes inside it.
    func expectSilent(_ op: String, _ args: [String: String] = [:]) async {
        _ = await call("foldStatus")
        let reply = await call(op, args)
        #expect(reply.ok)
        #expect(events.all.isEmpty, "\(op) must not echo its own change")
        await table.fold.followLitScreen()                // the next tick sees what the op's reply already carried
        #expect(events.all.isEmpty)
    }

    /// An outside change right after an own op still emits (the lit screen is whichever the op left lit).
    func expectOutsideChangeEmits(litInner: Bool) async {
        try? await Task.sleep(for: FoldState.followInterval + .milliseconds(50))   // past the follow throttle
        screens.setOrientation(.portraitUpsideDown, of: litInner ? 3 : 1)
        await table.fold.followLitScreen()
        #expect(events.all.count == 1)
    }
}

@Suite(.timeLimit(.minutes(1))) struct FoldOwnOpWiringTests {
    @Test func rotateIsNotEchoedButALaterOutsideChangeIs() async {
        let rig = OpsRig()
        await rig.expectSilent("rotate", ["direction": "right"])
        await rig.expectOutsideChangeEmits(litInner: true)
    }

    /// `orientationSet` does not wait for the screen to settle: nothing is sent during the op, and the first look after it
    /// reports the orientation the screen reached (the reply could not carry it yet).
    @Test func orientationSetIsNotEchoedDuringTheOp() async {
        let rig = OpsRig()
        _ = await rig.call("foldStatus")
        #expect(await rig.call("orientationSet", ["value": "landscapeLeft"]).ok)
        #expect(rig.events.all.isEmpty)
        await rig.table.fold.followLitScreen()
        #expect(rig.events.all == [WorkerPoseEvent(degrees: DeviceOrientation.landscapeLeft.degrees, screen: "inner", angle: 180)])
    }

    @Test func foldIsNotEchoed() async {
        let rig = OpsRig(innerLit: false)
        await rig.expectSilent("fold", ["angle": "180", "ms": "0"])
        #expect(rig.table.fold.snapshot.lit?.isMain == false)
        await rig.expectOutsideChangeEmits(litInner: true)
    }

    @Test func foldStatusIsNotEchoedWhenTheDeviceChangedBeforeIt() async {
        let rig = OpsRig(innerLit: false)
        _ = await rig.call("foldStatus")                  // seed: cover
        rig.screens.setInnerLit(true)                     // changed outside; the status op looks and reports it
        let reply = await rig.call("foldStatus")
        #expect(reply.result?["screen"] == "inner")
        #expect(rig.events.all.isEmpty)
        await rig.table.fold.followLitScreen()
        #expect(rig.events.all.isEmpty)
    }

    /// Before a screen's own orientation is readable the pose follows the tracked rotation (`trackedSource`), not portrait.
    @Test func theEventDegreesFollowTheTrackedRotation() async {
        let rig = OpsRig(innerLit: false)
        rig.screens.setOrientation(nil, of: 1)
        rig.screens.setOrientation(nil, of: 3)
        rig.table.orientation.value = .landscapeLeft
        _ = await rig.call("foldStatus")                  // seed: cover, shown = tracked
        rig.screens.setInnerLit(true)
        await rig.table.fold.followLitScreen()
        #expect(rig.events.all == [WorkerPoseEvent(degrees: DeviceOrientation.landscapeLeft.degrees, screen: "inner", angle: 180)])
    }
}

/// Blocks the first brightness read after `arm()` until released, so a test can run an own op while a look is in flight.
private final class GatedScreens: FoldScreenProviding, @unchecked Sendable {
    let inner = MovingScreens()
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var armed = false

    func arm() { lock.withLock { armed = true } }
    func waitUntilEntered() { entered.wait() }
    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func screens() throws -> [FoldScreen] { try inner.screens() }
    func brightness(of screen: FoldScreen) throws -> Double {
        let gate = lock.withLock { () -> Bool in
            defer { armed = false }
            return armed
        }
        if gate {
            entered.signal()
            release.wait()
        }
        return try inner.brightness(of: screen)
    }
    func orientation(of screen: FoldScreen) -> DeviceOrientation? { inner.orientation(of: screen) }
}

@Suite(.timeLimit(.minutes(1))) struct FoldLookInterleaveTests {
    @Test func aLookStartedBeforeAnOwnOpSettledKeepsTheHingeTheOpSet() async {
        let gated = GatedScreens()
        let state = FoldState()
        let events = Events()
        state.poseSink = { events.add($0) }
        let tracker = FoldScreenTracker(provider: gated, state: state, timing: instant)
        await tracker.refresh()                           // seed: cover lit, hinge 0
        gated.inner.setInnerLit(true)
        gated.arm()
        let stale = Task { await tracker.refresh() }      // captured the cover as its previous screen
        await Task.detached { gated.waitUntilEntered() }.value
        await state.performingOwnOp {                     // a fold settles on the inner screen at 120
            state.update { $0.lit = inner; $0.hinge = 120 }
        }
        gated.release.signal()
        _ = await stale.value
        #expect(state.snapshot.hinge == 120)
        #expect(events.all.isEmpty)
    }
}
