import CoreGraphics
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1581: which scroll events a sideways swipe over the sidebar takes, and which way the list slides.
@Suite(.timeLimit(.minutes(1))) struct SpaceSwipeTests {
    typealias Event = (stage: SpaceSwipe.Stage, dx: CGFloat, dy: CGFloat)

    /// Each event 1/16 s after the one before.
    private func run(_ events: [Event], allowed: Bool = true) -> [SpaceSwipe.Verdict] {
        var swipe = SpaceSwipe()
        return events.enumerated().map { index, event in
            swipe.handle(event.stage, dx: event.dx, dy: event.dy, at: 7 + Double(index) / 16, isAllowed: allowed)
        }
    }

    /// The fingers' whole way, from the first event on; the momentum is taken without effect.
    @Test func aSidewaysSwipeSaysHowFarItIs() {
        let verdicts = run([
            (.began, -1, 0), (.changed, -20, 1), (.changed, -40, 0), (.changed, 100, 30), (.ended, 0, 0), (.momentum, 80, 0),
        ])
        #expect(verdicts == [
            .hold, .take(.start(dx: -21)), .take(.move(dx: -61)), .take(.move(dx: 39)), .take(.end(dx: 39, velocity: 1000)), .take(nil),
        ])
    }

    @Test func restingFingersEndWithoutSpeed() {
        let verdicts = run([(.began, -30, 0), (.changed, 0, 0), (.changed, 0, 0), (.changed, 0, 0), (.ended, 0, 0)])
        #expect(verdicts.last == .take(.end(dx: -30, velocity: 0)))
    }

    @Test func aCancelledSwipeSaysSo() {
        #expect(run([(.began, -30, 0), (.changed, -90, 0), (.cancelled, 0, 0), (.momentum, -9, 0)]).suffix(2) == [.take(.cancel), .take(nil)])
    }

    /// A vertical or diagonal gesture is the list's to its end, sideways drift and momentum included.
    @Test(arguments: [(CGFloat(1), CGFloat(8)), (6, 5), (-6, -6)])
    func anythingNotClearlySidewaysIsTheLists(dx: CGFloat, dy: CGFloat) {
        let verdicts = run([(.began, 0, 1), (.changed, dx, dy), (.changed, -200, 0), (.ended, 0, 0), (.momentum, -50, 3)])
        #expect(verdicts == [.hold, .release, .pass, .pass, .pass])
    }

    @Test func aGestureTooSmallToTellGoesBackToTheList() {
        #expect(run([(.began, 1, 0), (.ended, 0, 0), (.momentum, 0, 2)]) == [.hold, .release, .pass])
    }

    @Test func aGestureThatBeganElsewhereOrDuringADragIsLeftAlone() {
        #expect(run([(.began, -30, 0), (.changed, -90, 0), (.ended, 0, 0), (.momentum, -90, 0)], allowed: false).allSatisfy { $0 == .pass })
        #expect(run([(.changed, -90, 0), (.momentum, -90, 0)]).allSatisfy { $0 == .pass }, "no beginning seen")
    }

    @Test func aWheelWithoutPhasesIsLeftAlone() {
        #expect(run([(.other, -90, 0), (.other, 0, 9)]) == [.pass, .pass])
    }

    // MARK: Travel

    typealias F = SpaceFixtures
    private static let order = [F.home, F.work, F.play]

    @Test func theListSlidesTowardsTheNewSpace() {
        var travel = SpaceTravel()
        travel.show(F.home, in: Self.order)
        #expect(travel.step == nil, "the first one shown")
        travel.show(F.play, in: Self.order)
        #expect(travel.step == 1)
        travel.show(F.play, in: Self.order)
        #expect(travel.step == 1, "drawn again")
        travel.show(F.work, in: Self.order)
        #expect(travel.step == -1)
    }

    @Test func aRemovedSpaceTravelsToItsNeighbour() {
        var travel = SpaceTravel()
        travel.show(F.work, in: Self.order)
        travel.show(F.home, in: [F.home, F.play])
        #expect(travel.step == -1)
        travel.show(F.play, in: [F.play])
        #expect(travel.step == 1, "the one after took its place")
    }

    @Test func anotherHostsSpaceDoesNotSlide() {
        var travel = SpaceTravel()
        travel.show(F.home, in: Self.order)
        let other = SpaceID(host: HostID(rawValue: "studio"), local: "main")
        travel.show(other, in: [other])
        #expect(travel.step == nil)
        travel.show(nil, in: [])
        #expect(travel.step == nil)
        travel.show(F.home, in: Self.order)
        #expect(travel.step == nil)
    }
}
