import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// One finger over a remote page on iOS (#444): tap = click, drag = wheel (with a glide after a flick), hold = right
/// click, hold then drag = a left-button drag. Points are page fractions; the page is drawn 1000 x 1000 points, so 0.01
/// is 10 points (the slop).
@Suite(.timeLimit(.minutes(1))) struct BrowserTouchInputTests {
    private func input() -> BrowserTouchInput { BrowserTouchInput(pageSize: CGSize(width: 1000, height: 1000)) }

    private func mouse(_ type: BrowserRemoteInput.MouseType, _ button: BrowserRemoteInput.Button, _ x: Double, _ y: Double,
                       clicks: Int) -> BrowserRemoteInput {
        .mouse(.init(type: type, button: button, x: x, y: y, clicks: clicks, modifiers: 0))
    }

    private func wheels(_ inputs: [BrowserRemoteInput]) -> [BrowserRemoteInput.Wheel] {
        inputs.compactMap { if case .wheel(let wheel) = $0 { wheel } else { nil } }
    }

    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func aTapClicksWhereTheFingerWentDown() {
        var touch = input()
        #expect(touch.pointer(.down, at: CGPoint(x: 0.2, y: 0.3), time: 0).isEmpty, "nothing goes until the finger is read")
        #expect(touch.pointer(.up, at: CGPoint(x: 0.2, y: 0.3), time: 0.1) == [
            mouse(.down, .left, 0.2, 0.3, clicks: 1), mouse(.up, .left, 0.2, 0.3, clicks: 1),
        ])
    }

    /// A wobble inside the slop is still a tap, at the first point.
    @Test func aWobbleInsideTheSlopIsStillATap() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0)
        #expect(touch.pointer(.move, at: CGPoint(x: 0.505, y: 0.505), time: 0.05).isEmpty)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.505, y: 0.505), time: 0.1) == [
            mouse(.down, .left, 0.5, 0.5, clicks: 1), mouse(.up, .left, 0.5, 0.5, clicks: 1),
        ])
    }

    @Test func aQuickSecondTapNearbyIsADoubleClickAndAThirdATriple() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0)
        _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.05)
        _ = touch.pointer(.down, at: CGPoint(x: 0.51, y: 0.5), time: 0.2)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.51, y: 0.5), time: 0.25) == [
            mouse(.down, .left, 0.51, 0.5, clicks: 2), mouse(.up, .left, 0.51, 0.5, clicks: 2),
        ])
        _ = touch.pointer(.down, at: CGPoint(x: 0.51, y: 0.5), time: 0.4)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.51, y: 0.5), time: 0.45).first == mouse(.down, .left, 0.51, 0.5, clicks: 3))
    }

    @Test func aLateOrFarSecondTapIsASingleClick() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0)
        _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.05)
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 1)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 1.05).first == mouse(.down, .left, 0.5, 0.5, clicks: 1), "late")
        _ = touch.pointer(.down, at: CGPoint(x: 0.6, y: 0.5), time: 1.2)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.6, y: 0.5), time: 1.25).first == mouse(.down, .left, 0.6, 0.5, clicks: 1), "far")
    }

    /// The finger moves down: the content follows it, so the page scrolls up (CDP dy negative), at the first point.
    @Test func aDragScrollsThePageWithTheFinger() throws {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0)
        let first = wheels(touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.55), time: 0.05))
        #expect(first.count == 1)
        let wheel = try #require(first.first)
        #expect(close(wheel.x, 0.5) && close(wheel.y, 0.5) && close(wheel.dx, 0) && close(wheel.dy, -0.05),
                "the slop's distance counts too")
        let next = try #require(wheels(touch.pointer(.move, at: CGPoint(x: 0.48, y: 0.57), time: 0.1)).first)
        #expect(close(next.dx, 0.02) && close(next.dy, -0.02) && close(next.y, 0.5), "still anchored where it began")
        #expect(touch.pointer(.up, at: CGPoint(x: 0.48, y: 0.57), time: 0.5).isEmpty, "no click after a scroll")
        #expect(!touch.isGliding, "the finger stopped before it lifted: no glide")
    }

    @Test func aFlickGlidesAndSlowsDownUntilItStops() throws {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.8), time: 0)
        _ = touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.7), time: 0.05)
        _ = touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.6), time: 0.1)  // 100 pt in 0.05 s = 2000 pt/s up
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.6), time: 0.11).isEmpty)
        #expect(touch.isGliding)
        let step = try #require(wheels(touch.glide(dt: 0.016)).first)
        #expect(step.dy > 0, "the finger went up: the page scrolls down")
        #expect(close(step.y, 0.8), "anchored where the drag began")
        let later = try #require(wheels(touch.glide(dt: 0.016)).first)
        #expect(later.dy < step.dy, "it slows down")
        var steps = 0
        while touch.isGliding, steps < 10_000 {
            _ = touch.glide(dt: 0.016)
            steps += 1
        }
        #expect(!touch.isGliding && steps < 10_000, "it stops by itself")
        #expect(touch.glide(dt: 0.016).isEmpty)
    }

    @Test func aSlowLiftDoesNotGlide() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0)
        #expect(!wheels(touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.52), time: 0.2)).isEmpty, "a scroll")
        _ = touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.521), time: 0.45)  // 1 pt in 0.25 s
        _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.521), time: 0.46)
        #expect(!touch.isGliding)
    }

    @Test func aNewTouchStopsTheGlide() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.8), time: 0)
        _ = touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.6), time: 0.05)
        _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.6), time: 0.06)
        #expect(touch.isGliding)
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0.2)
        #expect(!touch.isGliding)
        touch.stopGlide()
        #expect(touch.glide(dt: 0.016).isEmpty)
    }

    /// A tap that stops a glide only stops it (a scroll view's): no click on whatever was passing under the finger.
    /// A hold or a drag from that touch still acts.
    @Test func aTapThatStopsAGlideClicksNothing() {
        func gliding() -> BrowserTouchInput {
            var touch = input()
            _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.8), time: 0)
            _ = touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.6), time: 0.05)
            _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.6), time: 0.06)
            return touch
        }
        var touch = gliding()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0.2)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.25).isEmpty)
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0.4)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.45) == [
            mouse(.down, .left, 0.5, 0.5, clicks: 1), mouse(.up, .left, 0.5, 0.5, clicks: 1),
        ], "the next tap clicks, and starts a new click run")

        touch = gliding()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0.2)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.8).first == mouse(.down, .right, 0.5, 0.5, clicks: 1))

        touch = gliding()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0.2)
        #expect(!wheels(touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.4), time: 0.25)).isEmpty, "a drag still scrolls")
    }

    @Test func aHoldWithoutMovingIsARightClick() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.4, y: 0.4), time: 0)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.4, y: 0.4), time: BrowserTouchInput.holdDelay + 0.1) == [
            mouse(.down, .right, 0.4, 0.4, clicks: 1), mouse(.up, .right, 0.4, 0.4, clicks: 1),
        ])
    }

    /// Held long enough, then moved: a left-button drag from where it went down (text selection, sliders).
    @Test func aHoldThenDragIsAMouseDrag() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.2, y: 0.2), time: 0)
        #expect(touch.pointer(.move, at: CGPoint(x: 0.3, y: 0.2), time: 0.7) == [
            mouse(.down, .left, 0.2, 0.2, clicks: 1), mouse(.move, .left, 0.3, 0.2, clicks: 0),
        ])
        #expect(touch.pointer(.move, at: CGPoint(x: 0.35, y: 0.25), time: 0.8) == [mouse(.move, .left, 0.35, 0.25, clicks: 0)])
        #expect(touch.pointer(.up, at: CGPoint(x: 0.4, y: 0.25), time: 0.9) == [mouse(.up, .left, 0.4, 0.25, clicks: 1)])
        #expect(!touch.isGliding)
    }

    /// The touch turned into a pinch, or the system took it: an open drag lets go where it was; nothing else sends
    /// anything (no click, no glide).
    @Test func aCancelEndsAnOpenDragAndDropsEverythingElse() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.2, y: 0.2), time: 0)
        _ = touch.pointer(.move, at: CGPoint(x: 0.3, y: 0.2), time: 0.7)
        #expect(touch.pointer(.cancel, at: CGPoint(x: 0.9, y: 0.9), time: 0.8) == [mouse(.up, .left, 0.3, 0.2, clicks: 1)])

        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 1)
        #expect(touch.pointer(.cancel, at: CGPoint(x: 0.5, y: 0.5), time: 1.05).isEmpty, "a pending tap is dropped")

        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.8), time: 2)
        _ = touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.6), time: 2.05)
        #expect(touch.pointer(.cancel, at: CGPoint(x: 0.5, y: 0.6), time: 2.06).isEmpty)
        #expect(!touch.isGliding, "a cancelled scroll never glides")
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.6), time: 2.1).isEmpty, "a stray up after a cancel sends nothing")
    }

    /// A cancelled tap never counts toward a double click.
    @Test func aCancelledTapStartsNoClickRun() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0)
        _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.05)
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0.1)
        _ = touch.pointer(.cancel, at: CGPoint(x: 0.5, y: 0.5), time: 0.12)
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0.2)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.25).first == mouse(.down, .left, 0.5, 0.5, clicks: 1))
    }

    /// Edge: no picture yet (zero page size): nothing measures as a drag, a touch can only tap.
    @Test func withoutAPageSizeAFingerOnlyTaps() {
        var touch = BrowserTouchInput(pageSize: .zero)
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0)
        #expect(touch.pointer(.move, at: CGPoint(x: 0.9, y: 0.9), time: 0.05).isEmpty)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.9, y: 0.9), time: 0.1).first == mouse(.down, .left, 0.5, 0.5, clicks: 1))
    }

    /// Edge: moves and ups with no down (the tracker only reports a touch that started on the picture) send nothing.
    @Test func strayMovesAndUpsSendNothing() {
        var touch = input()
        #expect(touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.5), time: 0).isEmpty)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.1).isEmpty)
        #expect(touch.pointer(.cancel, at: CGPoint(x: 0.5, y: 0.5), time: 0.2).isEmpty)
    }

    /// A huge flick over a tiny picture: each glide step is clamped to the protocol's wheel limit.
    @Test func wheelStepsStayWithinTheProtocolLimit() throws {
        var touch = BrowserTouchInput(pageSize: CGSize(width: 10, height: 10))
        _ = touch.pointer(.down, at: CGPoint(x: 0, y: 0), time: 0)
        _ = touch.pointer(.move, at: CGPoint(x: 1, y: 1), time: 0.001)
        _ = touch.pointer(.up, at: CGPoint(x: 1, y: 1), time: 0.0011)
        let wheel = try #require(wheels(touch.glide(dt: 1)).first)
        #expect(close(abs(wheel.dx), BrowserRemoteInput.maxWheel) && close(abs(wheel.dy), BrowserRemoteInput.maxWheel))
    }

    // MARK: Notes mode (#1647)

    private func picking() -> BrowserTouchInput {
        var touch = input()
        #expect(touch.setPicks(true).isEmpty)
        return touch
    }

    @Test func aTapPicksOnceAndThePageGetsNothing() {
        var touch = picking()
        #expect(touch.takePick() == nil)
        _ = touch.pointer(.down, at: CGPoint(x: 0.2, y: 0.3), time: 0)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.2, y: 0.3), time: 0.1).isEmpty)
        #expect(touch.takePick() == CGPoint(x: 0.2, y: 0.3))
        #expect(touch.takePick() == nil, "taken once")
        _ = touch.pointer(.down, at: CGPoint(x: 0.4, y: 0.4), time: 1)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.4, y: 0.4), time: 2).isEmpty, "no right click")
        #expect(touch.takePick() == CGPoint(x: 0.4, y: 0.4), "a long tap picks too")
    }

    @Test func whilePickingEveryDragScrollsAndPicksNothing() {
        var touch = picking()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0)
        let sent = touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.4), time: 0.7)
        #expect(sent.count == 1 && wheels(sent).count == 1, "held first: still a scroll, never a drag")
        _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.4), time: 1.2)
        #expect(touch.takePick() == nil)
    }

    @Test func aTapThatStopsAGlidePicksNothing() {
        var touch = picking()
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.8), time: 0)
        _ = touch.pointer(.move, at: CGPoint(x: 0.5, y: 0.6), time: 0.05)
        _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.6), time: 0.06)
        #expect(touch.isGliding)
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 0.2)
        _ = touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 0.25)
        #expect(touch.takePick() == nil)
    }

    /// The mode begins or ends under a finger: the page's button is let go, and the lift does nothing.
    @Test func aTouchNeverStraddlesTheMode() {
        var touch = input()
        _ = touch.pointer(.down, at: CGPoint(x: 0.2, y: 0.2), time: 0)
        _ = touch.pointer(.move, at: CGPoint(x: 0.3, y: 0.2), time: 0.7)
        #expect(touch.setPicks(true) == [mouse(.up, .left, 0.3, 0.2, clicks: 1)])
        #expect(touch.setPicks(true).isEmpty)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.3, y: 0.2), time: 0.8).isEmpty && touch.takePick() == nil)

        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 1)
        #expect(touch.setPicks(false).isEmpty)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 1.05).isEmpty, "no click from the mode's touch")
        _ = touch.pointer(.down, at: CGPoint(x: 0.5, y: 0.5), time: 2)
        #expect(touch.pointer(.up, at: CGPoint(x: 0.5, y: 0.5), time: 2.05).first == mouse(.down, .left, 0.5, 0.5, clicks: 1))
    }
}
