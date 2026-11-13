import Foundation
import Testing
@testable import PercolatorUI

/// The terminal's destination bubble (#535): it appears once the pointer rests on a link, follows it while shown, and
/// never names a link the screen no longer holds.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalLinkHoverTests {
    private static let link = "https://example.com/"
    private let clock = ManualClock()
    private let hover: TerminalLinkHover
    private let screen = Screen()

    /// What the fake renderer answers, and where it was asked.
    @MainActor private final class Screen {
        var linkBelowX = 10.0
        var destination: String? = TerminalLinkHoverTests.link
        var asked: [CGPoint] = []
    }

    init() {
        hover = TerminalLinkHover(clock: clock)
        hover.lookup = { [screen] point in
            screen.asked.append(point)
            return point.x < screen.linkBelowX ? screen.destination : nil
        }
    }

    /// The pointer rests: the rest elapses, the bubble shows.
    private func rest() async {
        await clock.waitForSleepers(1)
        clock.advance(by: TerminalLinkHover.rest)
        _ = await HostFixtures.eventually { screen.asked.count > 0 && hover.isResting == false }
    }

    @Test func theBubbleShowsOnceThePointerRestsOnALink() async {
        hover.moved(to: CGPoint(x: 5, y: 1))
        #expect(hover.destination == nil)
        #expect(screen.asked.isEmpty)
        await rest()
        #expect(hover.destination == Self.link)
        #expect(screen.asked == [CGPoint(x: 5, y: 1)])
    }

    /// Crossing the terminal costs no lookups: each move restarts the rest, only where it ends is looked up.
    @Test func aPointerPassingOverLooksUpOnlyWhereItStops() async {
        hover.moved(to: CGPoint(x: 5, y: 1))
        await clock.waitForSleepers(1)
        hover.moved(to: CGPoint(x: 6, y: 1))
        await rest()
        #expect(screen.asked == [CGPoint(x: 6, y: 1)])
        #expect(hover.destination == Self.link)
    }

    /// While shown it follows the pointer at once: off the link it goes, without waiting for a rest.
    @Test func whileShownTheBubbleFollowsThePointer() async {
        hover.moved(to: CGPoint(x: 5, y: 1))
        await rest()
        hover.moved(to: CGPoint(x: 20, y: 1))
        #expect(hover.destination == nil)
        #expect(screen.asked.last == CGPoint(x: 20, y: 1))
    }

    /// New output, a scroll or a resize under a resting pointer: looked up again, so the bubble names what a click opens.
    @Test func aChangedScreenUnderTheRestingPointerIsLookedUpAgain() async {
        hover.moved(to: CGPoint(x: 5, y: 1))
        await rest()
        screen.destination = "https://evil.example/"
        hover.contentChanged()
        #expect(hover.destination == "https://evil.example/")
        screen.destination = nil
        hover.contentChanged()
        #expect(hover.destination == nil)
    }

    /// Before the pointer rests and after it leaves, a changed screen asks nothing.
    @Test func aChangedScreenAsksNothingUnlessThePointerRests() async {
        hover.contentChanged()
        hover.moved(to: CGPoint(x: 5, y: 1))
        hover.contentChanged()
        #expect(screen.asked.isEmpty)
        await rest()
        hover.ended()
        hover.contentChanged()
        #expect(screen.asked.count == 1)
    }

    @Test func leavingHidesTheBubbleAndCancelsTheRest() async {
        hover.moved(to: CGPoint(x: 5, y: 1))
        await rest()
        hover.ended()
        #expect(hover.destination == nil)
        hover.moved(to: CGPoint(x: 5, y: 1))
        await clock.waitForSleepers(1)
        hover.ended()
        #expect(await HostFixtures.eventually { clock.sleeperCount == 0 })
        clock.advance(by: TerminalLinkHover.rest)
        #expect(screen.asked.count == 1)
        #expect(hover.destination == nil)
    }

    @Test func withoutARendererNothingShows() async {
        let hover = TerminalLinkHover(clock: clock)
        hover.moved(to: CGPoint(x: 5, y: 1))
        await clock.waitForSleepers(1)
        clock.advance(by: TerminalLinkHover.rest)
        #expect(await HostFixtures.eventually { !hover.isResting })
        #expect(hover.destination == nil)
    }
}
