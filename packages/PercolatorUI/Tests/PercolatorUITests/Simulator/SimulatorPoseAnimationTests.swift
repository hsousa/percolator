import CoreGraphics
import Foundation
import PercolatorProtocol
import SwiftUI
import Testing

@testable import PercolatorUI

@Suite("SimulatorPoseAnimation", .timeLimit(.minutes(1)))
struct SimulatorPoseAnimationTests {
    private func pose(_ degrees: Int = 0, lit: SimulatorFrameScreen? = nil, frame: String? = "f", shows: Bool = true) -> SimulatorPoseState {
        SimulatorPoseState(degrees: degrees, litScreen: lit, activeFrameID: frame, showsFrame: shows)
    }

    private func duration(_ from: SimulatorPoseState?, _ to: SimulatorPoseState?, reduceMotion: Bool = false) -> TimeInterval {
        SimulatorPoseChange.duration(from: from, to: to, reduceMotion: reduceMotion)
    }

    @Test func aRotationTakesTheTurnsDuration() {
        #expect(duration(pose(0), pose(90)) == Motion.toggleDuration)
        #expect(duration(pose(270), pose(0)) == Motion.toggleDuration, "270 -> 0 is a quarter turn")
        #expect(duration(pose(0), pose(180)) == Motion.toggleDuration * 1.5, "a half turn takes longer")
    }

    @Test func aFoldOrAFrameSwapTakesOneToggle() {
        #expect(duration(pose(lit: .cover, frame: "cover"), pose(lit: .inner, frame: "inner")) == Motion.toggleDuration)
        #expect(duration(pose(lit: .cover), pose(lit: .inner)) == Motion.toggleDuration, "lit screen alone")
        #expect(duration(pose(frame: "a"), pose(frame: "b")) == Motion.toggleDuration, "frame id alone")
    }

    /// A fold swaps screens with their own turns (cover 0, inner 270): the fold animation covers it (#292), so the
    /// group's turn snaps while the settle window still runs one toggle.
    @Test func aFoldsTurnSnaps() {
        let cover = pose(0, lit: .cover, frame: "cover"), inner = pose(270, lit: .inner, frame: "inner")
        #expect(duration(cover, inner) == Motion.toggleDuration)
        #expect(SimulatorPoseChange.turnDuration(from: cover, to: inner, reduceMotion: false) == 0)
        #expect(SimulatorPoseChange.turnDuration(from: pose(0), to: pose(90), reduceMotion: false) == Motion.toggleDuration)
        #expect(SimulatorPoseChange.turnDuration(from: pose(0), to: pose(90), reduceMotion: true) == 0)
    }

    @Test func reduceMotionIsInstant() {
        #expect(duration(pose(0), pose(90), reduceMotion: true) == 0)
        #expect(duration(pose(0), pose(180), reduceMotion: true) == 0)
        #expect(duration(pose(lit: .cover), pose(lit: .inner), reduceMotion: true) == 0)
    }

    @Test func nothingAnimatesWithoutARealPoseChange() {
        #expect(duration(pose(90), pose(90)) == 0, "same pose")
        #expect(duration(nil, pose(90)) == 0, "first state: nothing to animate from")
        #expect(duration(pose(90), nil) == 0, "state lost")
        #expect(duration(nil, nil) == 0)
        #expect(duration(pose(0), pose(10)) == 0, "a hostile value that snaps to the same quarter")
    }

    @Test func showingOrHidingTheFrameIsNotAPoseChange() {
        #expect(duration(pose(frame: "f", shows: true), pose(frame: nil, shows: false)) == 0)
        #expect(duration(pose(90, frame: "f", shows: true), pose(180, frame: nil, shows: false)) == 0, "the toggle animates itself")
    }

    @Test func aPoseNeedsAStateAndAnAttachment() throws {
        let state = SimulatorDeviceState(udid: "u", status: .running, orientationDegrees: 90, litScreen: .inner)
        #expect(SimulatorPoseState.make(deviceState: nil, hasAttachment: true, showsFrame: true) == nil)
        #expect(SimulatorPoseState.make(deviceState: state, hasAttachment: false, showsFrame: true) == nil)
        let made = try #require(SimulatorPoseState.make(deviceState: state, hasAttachment: true, showsFrame: true))
        #expect(made.degrees == 90)
        #expect(made.litScreen == .inner)
    }

    private func duo(lit: SimulatorFrameScreen?, hinge: Double? = 180) -> SimulatorDeviceState {
        SimulatorDeviceState(udid: "u", status: .running, foldable: true, hinge: hinge,
                             frames: [SimulatorFrameLayoutTests.cover, SimulatorFrameLayoutTests.inner], litScreen: lit)
    }

    @Test func theFrameIDComesFromTheSizeIndependentPickSoASizeOnlyChangeNeverLooksLikeASwap() throws {
        let state = duo(lit: .inner)
        let sized = SimulatorFrameLayoutTests.make(frames: state.frames, foldable: true, hinge: 180, lit: .inner,
                                                   pixels: SimulatorFrameLayoutTests.innerPixels, available: CGSize(width: 700, height: 600))
        #expect(sized.activeFrameID == "inner")
        let degenerate = SimulatorFrameLayout.zero      // a zero-size pass or the frame arriving after the attachment
        #expect(degenerate.activeFrameID == nil)
        let a = try #require(SimulatorPoseState.make(deviceState: state, hasAttachment: true, showsFrame: true))
        #expect(a.activeFrameID == "inner", "independent of any layout")
        #expect(duration(a, SimulatorPoseState.make(deviceState: state, hasAttachment: true, showsFrame: true)) == 0)
    }

    @Test func theFrameIDFollowsTheLitScreenAndHingeAndIsNilWithoutAFrameOrHidden() throws {
        func id(_ state: SimulatorDeviceState, shows: Bool = true) throws -> String? {
            try #require(SimulatorPoseState.make(deviceState: state, hasAttachment: true, showsFrame: shows)).activeFrameID
        }
        #expect(try id(duo(lit: .cover)) == "cover")
        #expect(try id(duo(lit: .inner)) == "inner")
        #expect(try id(duo(lit: nil, hinge: 0)) == "cover", "unknown lit screen: closed hinge")
        #expect(try id(duo(lit: nil, hinge: 180)) == "inner")
        #expect(try id(duo(lit: .inner), shows: false) == nil, "hidden")
        #expect(try id(SimulatorDeviceState(udid: "u", status: .running)) == nil, "no frames")
    }

    @Test func theLayoutIsEquatableAndTheDrawingIdentityFollowsTheFrameIdAndRotation() {
        var layout = SimulatorFrameLayout.zero
        #expect(layout == .zero)
        layout.activeFrameID = "cover"
        layout.imageRotation = 0
        #expect(layout != .zero)
        let base = SimulatorFrameDrawing.imageIdentity(layout)
        var moved = layout
        moved.body = CGRect(x: 1, y: 2, width: 3, height: 4)
        moved.screen = CGRect(x: 1, y: 2, width: 3, height: 4)
        #expect(SimulatorFrameDrawing.imageIdentity(moved) == base, "rects alone keep the image")
        var other = layout
        other.activeFrameID = "inner"
        #expect(SimulatorFrameDrawing.imageIdentity(other) != base, "a cover <-> inner swap is a new picture")
        var turned = layout
        turned.imageRotation = 90
        #expect(SimulatorFrameDrawing.imageIdentity(turned) == base, "a rotation keeps the picture: the whole group turns")
        var none = layout
        none.activeFrameID = nil
        #expect(SimulatorFrameDrawing.imageIdentity(none) != base)
    }
}

@Suite("SimulatorPoseSettleWiring", .timeLimit(.minutes(1)))
@MainActor struct SimulatorPoseSettleWiringTests {
    private let clock = ManualClock()

    private func pose(_ degrees: Int = 0, lit: SimulatorFrameScreen? = nil, shows: Bool = true) -> SimulatorPoseState {
        SimulatorPoseState(degrees: degrees, litScreen: lit, activeFrameID: "f", showsFrame: shows)
    }

    @Test func aRotationOpensTheWindowForItsDuration() {
        let settling = SimulatorPoseSettling(clock: clock)
        let duration = settling.poseChanged(from: pose(0), to: pose(90), reduceMotion: false)
        #expect(duration == Motion.toggleDuration)
        #expect(settling.isSettling)
        settling.cancel()
    }

    @Test func aFoldOpensTheWindowByLitScreen() {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.poseChanged(from: pose(lit: .cover), to: pose(lit: .inner), reduceMotion: false)
        #expect(settling.isSettling)
        settling.cancel()
    }

    @Test func firstAppearanceUnchangedPoseFrameToggleAndReduceMotionOpenNothing() {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.poseChanged(from: nil, to: pose(90), reduceMotion: false)
        #expect(!settling.isSettling, "the first state (appearance, reconnect) never settles")
        settling.poseChanged(from: pose(90), to: pose(90), reduceMotion: false)
        #expect(!settling.isSettling, "an unrelated state change leaves the pose equal")
        settling.poseChanged(from: pose(90, shows: true), to: pose(90, shows: false), reduceMotion: false)
        #expect(!settling.isSettling, "the frame toggle animates by itself")
        settling.poseChanged(from: pose(0), to: pose(90), reduceMotion: true)
        #expect(!settling.isSettling, "Reduce Motion")
        #expect(clock.sleeperCount == 0)
    }

    @Test func aFrameToggleDuringARotationLeavesTheOpenWindowAlone() {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.poseChanged(from: pose(0), to: pose(90), reduceMotion: false)
        #expect(settling.isSettling)
        let duration = settling.poseChanged(from: pose(90, shows: true), to: pose(90, shows: false), reduceMotion: false)
        #expect(duration == 0)
        #expect(settling.isSettling, "the group's turn keeps running: the gate stays")
        settling.cancel()
    }

    @Test func aNoOpChangeEndsAnOpenWindow() {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.poseChanged(from: pose(0), to: pose(90), reduceMotion: false)
        settling.poseChanged(from: nil, to: nil, reduceMotion: false)
        #expect(!settling.isSettling)
    }

    @Test func isSettlingPoseCoversTheGapBeforeTheWindowOpens() {
        let a = pose(0), b = pose(90)
        #expect(!SimulatorPoseSettling.isSettlingPose(isSettling: false, settledPose: a, pose: a))
        #expect(SimulatorPoseSettling.isSettlingPose(isSettling: false, settledPose: a, pose: b), "body shows b, onChange not yet run")
        #expect(SimulatorPoseSettling.isSettlingPose(isSettling: true, settledPose: b, pose: b))
        #expect(!SimulatorPoseSettling.isSettlingPose(isSettling: false, settledPose: nil, pose: nil))
        let settling = SimulatorPoseSettling(clock: clock)
        #expect(settling.isSettlingPose(settledPose: a, pose: b))
        #expect(!settling.isSettlingPose(settledPose: b, pose: b))
    }
}

@Suite("SimulatorFrameAnimationDecision", .timeLimit(.minutes(1)))
struct SimulatorFrameAnimationDecisionTests {
    @Test func aTurnAddsItsEaseAndOtherwiseLeavesTheTransactionAlone() {
        let toggle = Animation.easeInOut(duration: 0.25)
        #expect(SimulatorFrameDrawing.layoutAnimation(poseDuration: 0, current: toggle) == toggle,
                "no turn duration (first angle, Reduce Motion): the transaction's own animation is kept")
        #expect(SimulatorFrameDrawing.layoutAnimation(poseDuration: 0, current: nil) == nil)
        #expect(SimulatorFrameDrawing.layoutAnimation(poseDuration: .nan, current: toggle) == toggle)
        #expect(SimulatorFrameDrawing.layoutAnimation(poseDuration: 0.4, current: nil) == .easeInOut(duration: 0.4))
        #expect(SimulatorFrameDrawing.layoutAnimation(poseDuration: 0.4, current: toggle) == .easeInOut(duration: 0.4))
    }
}

@Suite("SimulatorFramePrefetch", .timeLimit(.minutes(1)))
struct SimulatorFramePrefetchTests {
    @Test func loadsEveryDeviceFrameNotYetCachedActiveFirstDeduped() {
        #expect(SimulatorFramePrefetch.plan(frameIDs: ["cover", "inner"], active: "inner", cached: []) == ["inner", "cover"])
        #expect(SimulatorFramePrefetch.plan(frameIDs: ["cover", "inner", "cover"], active: nil, cached: []) == ["cover", "inner"])
        #expect(SimulatorFramePrefetch.plan(frameIDs: ["cover", "inner"], active: "inner", cached: ["inner"]) == ["cover"])
        #expect(SimulatorFramePrefetch.plan(frameIDs: ["cover", "inner"], active: "cover", cached: ["cover", "inner"]).isEmpty)
    }

    @Test func anActiveIDOutsideTheDeviceListIsNotInvented() {
        #expect(SimulatorFramePrefetch.plan(frameIDs: ["a"], active: "zzz", cached: []) == ["a"])
    }

    @Test func isBoundedByTheCacheLimit() {
        let ids = (0..<10).map { "f\($0)" }
        let plan = SimulatorFramePrefetch.plan(frameIDs: ids, active: "f7", cached: [])
        #expect(plan.count == SimulatorFrameImageCache<Int>.limit)
        #expect(plan.first == "f7")
    }

    @Test func aCachedSwapTargetIsAHit() {
        var cache = SimulatorFrameImageCache<Int>()
        cache.insert(1, for: "cover")
        cache.insert(2, for: "inner")
        #expect(cache["cover"] == 1 && cache["inner"] == 2, "both Duo frames at hand: a swap finds its image")
        #expect(SimulatorFramePrefetch.plan(frameIDs: ["cover", "inner"], active: "cover", cached: cache.ids).isEmpty)
    }

    @Test func theFramesAngleIsCumulativeAlongTheShortestTurn() {
        var tracker = SimulatorRotationTracker()
        #expect(tracker.angle(for: 0) == 0)
        #expect(tracker.angle(for: 0) == 0, "asking again is idempotent")
        #expect(tracker.angle(for: 90) == 90)
        #expect(tracker.angle(for: 90) == 90)
        #expect(tracker.angle(for: 0) == 0, "back counter-clockwise, never through 270")
        #expect(tracker.angle(for: 270) == -90)
        #expect(tracker.angle(for: 0) == 0, "270 -> 0 is a quarter turn forward")
        #expect(tracker.angle(for: 180) == 180, "a half turn continues clockwise")
        #expect(tracker.angle(for: 270) == 270)
        #expect(tracker.angle(for: 0) == 360, "270 -> 0 keeps turning clockwise")
        var first = SimulatorRotationTracker()
        #expect(first.angle(for: 270) == 270, "the first rotation is taken as is (no animation from nothing)")
    }
}
