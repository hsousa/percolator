import Foundation
import Testing
@testable import PercolatorSimWorkerKit

@Suite(.timeLimit(.minutes(1))) struct FoldCoreTests {
    /// Both Duo screens report display class 0 (verified live), so the cover is the lowest screen id, whatever the order.
    @Test func theCoverIsTheLowestScreenID() {
        #expect(CoverScreen.id(among: [3, 1]) == 1)
        #expect(CoverScreen.id(among: [1, 3]) == 1)
        #expect(CoverScreen.id(among: [3]) == 3)
        #expect(CoverScreen.id(among: []) == nil)
    }

    @Test func aScreenIDMustFitUInt32() {
        #expect(ScreenID.validated(3) == 3)
        #expect(ScreenID.validated(0) == 0)
        #expect(ScreenID.validated(-1) == nil)
        #expect(ScreenID.validated(nil) == nil)
        #expect(ScreenID.validated(Int(UInt32.max)) == UInt32.max)
        #expect(ScreenID.validated(Int(UInt32.max) + 1) == nil)
    }

    @Test func oneSnapshotGivesTheTouchContext() {
        let state = FoldState()
        #expect(state.touchContext(tracked: .landscapeLeft) == (.landscapeLeft, 0))
        state.update { $0.screens = [Self.cover, Self.inner]; $0.lit = Self.inner; $0.orientation = .landscapeRight }
        #expect(state.touchContext(tracked: .portrait) == (.landscapeRight, 3))
        state.update { $0.orientation = nil }
        #expect(state.touchContext(tracked: .landscapeLeft) == (.landscapeLeft, 3))
    }

    /// A stale tracked rotation never turns the closed cover: its own orientation is the truth.
    @Test func theCoverShowsItsOwnOrientationNotAStaleTrackedRotation() {
        let state = FoldState()
        state.update { $0.screens = [Self.cover, Self.inner]; $0.lit = Self.cover; $0.orientation = .portrait }
        #expect(state.touchContext(tracked: .landscapeRight) == (.portrait, 0))
    }

    /// The closed cover's own `uiOrientation` stays portrait for portrait-only content; the guest's pose is what turns.
    @Test func theCoversGuestPoseTurnsThePictureAndTheTouchMapping() {
        let state = FoldState()
        state.update { $0.screens = [Self.cover, Self.inner]; $0.lit = Self.cover; $0.orientation = .portrait; $0.coverPose = .landscapeLeft }
        #expect(state.touchContext(tracked: .portrait) == (.landscapeLeft, 0))
        #expect(state.effectiveOrientation(tracked: .portrait) == .landscapeLeft)
        state.update { $0.coverPose = nil }
        #expect(state.effectiveOrientation(tracked: .landscapeRight) == .portrait)
    }

    @Test func theInnerScreenNeverUsesTheCoversPose() {
        let state = FoldState()
        state.update { $0.screens = [Self.cover, Self.inner]; $0.lit = Self.inner; $0.orientation = .landscapeRight; $0.coverPose = .portraitUpsideDown }
        #expect(state.effectiveOrientation(tracked: .portrait) == .landscapeRight)
    }

    /// A log read already running when we rotated still returns the old pose: it must not undo the rotate.
    @Test func aPoseReadStartedBeforeOurRotateCannotOverwriteIt() {
        let state = FoldState()
        let t0 = ContinuousClock.now
        state.coverRotated(to: .landscapeLeft, now: t0)
        state.applyPoseRead(GuestPose(cover: .portrait, inner: nil), startedAt: t0 + .milliseconds(100))        // inside the hold
        #expect(state.snapshot.coverPose == .landscapeLeft)
        state.applyPoseRead(GuestPose(cover: .portrait, inner: nil), startedAt: t0 + FoldState.poseHold + .milliseconds(1))   // after it: the log is truth
        #expect(state.snapshot.coverPose == .portrait)
        state.applyPoseRead(GuestPose(cover: nil, inner: nil), startedAt: t0 + FoldState.poseHold + .seconds(1))   // ambiguous clears it
        #expect(state.snapshot.coverPose == nil)
    }

    @Test func aPoseReadStoresClearsAndHoldsTheInnerPose() {
        let state = FoldState()
        let t0 = ContinuousClock.now
        state.applyPoseRead(GuestPose(cover: .portrait, inner: .landscapeRight), startedAt: t0)
        #expect(state.snapshot.innerPose == .landscapeRight)
        state.applyPoseRead(GuestPose(cover: .portrait, inner: nil), startedAt: t0 + .seconds(1))
        #expect(state.snapshot.innerPose == nil)
        state.applyPoseRead(GuestPose(cover: .portrait, inner: .landscapeLeft), startedAt: t0 + .seconds(2))
        state.coverRotated(to: .landscapeLeft, now: t0 + .seconds(3))
        state.applyPoseRead(GuestPose(cover: .portrait, inner: nil), startedAt: t0 + .seconds(3) + .milliseconds(100))   // inside the hold
        #expect(state.snapshot.innerPose == .landscapeLeft)
    }

    @Test func aRotateTurnsFromTheCoversPoseNotTheStaleTrackedRotation() {
        let state = FoldState()
        #expect(state.rotationBase(tracked: .landscapeLeft) == .landscapeLeft)   // not a foldable
        state.update { $0.screens = [Self.cover, Self.inner]; $0.lit = Self.cover; $0.coverPose = .portraitUpsideDown }
        #expect(state.rotationBase(tracked: .landscapeLeft) == .portraitUpsideDown)
        state.update { $0.lit = Self.inner }
        #expect(state.rotationBase(tracked: .landscapeLeft) == .landscapeLeft)
        state.update { $0.lit = Self.cover; $0.coverPose = nil }
        #expect(state.rotationBase(tracked: .landscapeLeft) == .landscapeLeft)
    }

    static let cover = FoldScreen(id: 1, width: 1398, height: 2034, isMain: true)
    static let inner = FoldScreen(id: 3, width: 2007, height: 2853, isMain: false)

    @Test func capabilityNameIsKnown() {
        #expect(Capabilities.names.contains("fold"))
    }

    // MARK: lit screen

    @Test func theBrighterScreenIsLit() {
        #expect(LitScreen.pick([(Self.cover, 0), (Self.inner, 90)], previous: nil) == Self.inner)
        #expect(LitScreen.pick([(Self.cover, 120), (Self.inner, 0.4)], previous: Self.inner) == Self.cover)
    }

    @Test func allBlackKeepsThePreviousScreenElseTheMainOne() {
        #expect(LitScreen.pick([(Self.cover, 0), (Self.inner, 0)], previous: Self.inner) == Self.inner)
        #expect(LitScreen.pick([(Self.inner, 0), (Self.cover, 0)], previous: nil) == Self.cover)
        #expect(LitScreen.pick([(Self.cover, 1), (Self.inner, 0)], previous: Self.inner) == Self.inner)
    }

    @Test func nonFiniteReadingsAreIgnoredAndNoReadingsIsNil() {
        #expect(LitScreen.pick([(Self.cover, .nan), (Self.inner, 50)], previous: nil) == Self.inner)
        #expect(LitScreen.pick([], previous: Self.cover) == nil)
        #expect(LitScreen.pick([(Self.cover, .infinity)], previous: nil) == nil)
    }

    // MARK: pixels

    private func bgra(width: Int, height: Int, bytesPerRow: Int? = nil, value: UInt8) -> [UInt8] {
        let stride = bytesPerRow ?? width * 4
        var bytes = [UInt8](repeating: 0, count: stride * height)
        for y in 0..<height { for x in 0..<width { for c in 0..<3 { bytes[y * stride + x * 4 + c] = value }; bytes[y * stride + x * 4 + 3] = 255 } }
        return bytes
    }

    @Test func meanBrightnessOfUniformAndBlackBuffers() {
        let white = bgra(width: 64, height: 32, bytesPerRow: 320, value: 200)
        let black = bgra(width: 64, height: 32, value: 0)
        #expect(white.withUnsafeBytes { PixelSampling.meanBrightness($0, width: 64, height: 32, bytesPerRow: 320) } == 200)
        #expect(black.withUnsafeBytes { PixelSampling.meanBrightness($0, width: 64, height: 32, bytesPerRow: 256) } == 0)
    }

    @Test func meanBrightnessRejectsBadGeometry() {
        let bytes = bgra(width: 8, height: 8, value: 9)
        bytes.withUnsafeBytes { raw in
            #expect(PixelSampling.meanBrightness(raw, width: 0, height: 8, bytesPerRow: 32) == nil)
            #expect(PixelSampling.meanBrightness(raw, width: 8, height: 8, bytesPerRow: 16) == nil)
            #expect(PixelSampling.meanBrightness(raw, width: 8, height: 9, bytesPerRow: 32) == nil)
            #expect(PixelSampling.meanBrightness(raw, width: 8, height: 8, bytesPerRow: .max) == nil)
        }
    }

    @Test func aTinyScreenStillSamplesInsideTheBuffer() {
        let bytes = bgra(width: 1, height: 1, value: 80)
        #expect(bytes.withUnsafeBytes { PixelSampling.meanBrightness($0, width: 1, height: 1, bytesPerRow: 4) } == 80)
    }

    // MARK: orientation and target

    @Test func uiOrientationMapsToTheClockwiseTurnOfTheDrawnContent() {
        #expect(ScreenOrientation.deviceOrientation(uiOrientation: 1) == .portrait)
        #expect(ScreenOrientation.deviceOrientation(uiOrientation: 2) == .portraitUpsideDown)
        #expect(ScreenOrientation.deviceOrientation(uiOrientation: 3)?.degrees == 90)
        #expect(ScreenOrientation.deviceOrientation(uiOrientation: 4)?.degrees == 270)
        #expect(ScreenOrientation.deviceOrientation(uiOrientation: 0) == nil)
        #expect(ScreenOrientation.deviceOrientation(uiOrientation: 5) == nil)
        #expect(ScreenOrientation.deviceOrientation(uiOrientation: -1) == nil)
    }

    @Test func theDigitizerTargetIsZeroForMainAndFlaggedForInner() {
        #expect(TouchTarget.value(for: nil) == 0)
        #expect(TouchTarget.value(for: Self.cover) == 0)
        #expect(TouchTarget.value(for: Self.inner) == 3)
        #expect(TouchTarget.value(for: FoldScreen(id: 1, width: 1, height: 1, isMain: false)) == 1)
    }

    // MARK: policy

    @Test func screenSwapThresholds() {
        #expect(FoldPolicy.expectsInner(angle: 180) == true)
        #expect(FoldPolicy.expectsInner(angle: 85.1) == true)
        #expect(FoldPolicy.expectsInner(angle: 85) == nil)
        #expect(FoldPolicy.expectsInner(angle: 90) == true)
        #expect(FoldPolicy.expectsInner(angle: 20) == nil)
        #expect(FoldPolicy.expectsInner(angle: 19.9) == false)
        #expect(FoldPolicy.expectsInner(angle: 0) == false)
        #expect(FoldPolicy.defaultHinge(innerLit: true) == 180)
        #expect(FoldPolicy.defaultHinge(innerLit: false) == 0)
    }

    // MARK: state

    @Test func aSingleScreenStateChangesNothing() {
        let state = FoldState()
        #expect(!state.isFoldable)
        #expect(state.effectiveOrientation(tracked: .landscapeLeft) == .landscapeLeft)
        #expect(state.touchTarget == 0)
        #expect(state.litScreenID() == nil)
        state.update { $0.screens = [Self.cover]; $0.lit = Self.cover; $0.orientation = .landscapeRight }
        #expect(!state.isFoldable)
        #expect(state.effectiveOrientation(tracked: .portrait) == .portrait)
    }

    /// The picture follows the lit screen's own orientation (the guest app adapts to a rotate); the tracked rotation only
    /// stands in until a screen was read.
    @Test func theShownOrientationIsTheScreensOwnElseTheTrackedRotation() {
        #expect(FoldState.shown(screen: .portrait, tracked: .landscapeRight) == .portrait)
        #expect(FoldState.shown(screen: .landscapeLeft, tracked: .portrait) == .landscapeLeft)
        #expect(FoldState.shown(screen: nil, tracked: .landscapeLeft) == .landscapeLeft)
    }

    @Test func aFoldableStateUsesTheLitScreen() {
        let state = FoldState()
        state.update { $0.screens = [Self.cover, Self.inner]; $0.lit = Self.inner; $0.orientation = .landscapeRight }
        #expect(state.isFoldable)
        #expect(state.effectiveOrientation(tracked: .portrait) == .landscapeRight)
        #expect(state.touchTarget == 3)
        #expect(state.litScreenID() == 3)
        state.update { $0.orientation = nil }
        #expect(state.effectiveOrientation(tracked: .landscapeLeft) == .landscapeLeft)
    }
}
