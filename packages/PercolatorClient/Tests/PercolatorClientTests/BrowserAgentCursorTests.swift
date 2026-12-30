import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1682: the cursor drawn where an agent acts.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserAgentCursorTests {
    private func pointer(_ kind: BrowserAgentPointer.Kind, _ x: Double = 0.5) throws -> BrowserAgentPointer {
        try #require(BrowserAgentPointer(kind: kind, x: x, y: 0.5))
    }

    @Test func itAppearsInPlaceGlidesFromThereAndFades() async throws {
        let clock = ManualClock()
        let cursor = BrowserAgentCursor(clock: clock)
        #expect(try !cursor.glides(to: pointer(.move)))
        try cursor.show(pointer(.move), animated: true)
        #expect(try cursor.isShown && cursor.pointer == pointer(.move) && cursor.ripple == nil)
        #expect(try cursor.glides(to: pointer(.move, 0.9)))
        #expect(try !cursor.glides(to: pointer(.click, 0.501)))
        await clock.waitForSleepers(1)
        clock.advance(by: BrowserAgentCursor.linger)
        #expect(await waitFor { !cursor.isShown })
        #expect(try !cursor.glides(to: pointer(.move, 0.9)), "it never flies in from where it faded")
    }

    @Test func eachActionKeepsItOnScreen() async throws {
        let clock = ManualClock()
        let cursor = BrowserAgentCursor(clock: clock)
        try cursor.show(pointer(.move), animated: false)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(1400))
        try cursor.show(pointer(.click), animated: false)
        await clock.waitForSleeper(dueWithin: BrowserAgentCursor.linger)
        clock.advance(by: .milliseconds(1400))
        #expect(cursor.isShown)
        clock.advance(by: .milliseconds(100))
        #expect(await waitFor { !cursor.isShown })
    }

    @Test func clicksOnOneSpotRippleEachTime() throws {
        let cursor = BrowserAgentCursor(clock: ManualClock())
        try cursor.show(pointer(.click), animated: true)
        let first = try #require(cursor.ripple)
        try cursor.show(pointer(.click), animated: true)
        #expect(cursor.ripple?.id != first.id)
        #expect(try cursor.ripple?.pointer == pointer(.click))
    }

    /// A busy app gets the move and the click together, or only the click.
    @Test(arguments: [true, false]) func aClickOnTheWayRipplesOnArrival(moved: Bool) async throws {
        let clock = ManualClock()
        let cursor = BrowserAgentCursor(clock: clock)
        try cursor.show(pointer(.scroll, 0.1), animated: true)
        if moved { try cursor.show(pointer(.move, 0.9), animated: true) }
        try cursor.show(pointer(.click, 0.9), animated: true)
        #expect(cursor.ripple == nil)
        await clock.waitForSleeper(dueWithin: BrowserAgentPointer.glide)
        clock.advance(by: BrowserAgentPointer.glide)
        #expect(await waitFor { cursor.ripple != nil })
        #expect(try cursor.ripple?.pointer == pointer(.click, 0.9))
    }

    @Test func withoutMotionAClickRipplesAtOnce() throws {
        let cursor = BrowserAgentCursor(clock: ManualClock())
        try cursor.show(pointer(.scroll, 0.1), animated: false)
        try cursor.show(pointer(.click, 0.9), animated: false)
        #expect(cursor.ripple != nil)
    }

    /// A page drawn anew after the fade (its picture came back) never plays the last click again.
    @Test func aFadedCursorLeavesNoRipple() throws {
        let cursor = BrowserAgentCursor(clock: ManualClock())
        try cursor.show(pointer(.click), animated: true)
        let first = try #require(cursor.ripple)
        cursor.hide()
        #expect(cursor.ripple == nil)
        try cursor.show(pointer(.click), animated: true)
        #expect(cursor.ripple != nil && cursor.ripple?.id != first.id)
    }

    /// The person took the page: a click still on its way never ripples.
    @Test func hidingDropsAClickOnItsWay() async throws {
        let clock = ManualClock()
        let cursor = BrowserAgentCursor(clock: clock)
        try cursor.show(pointer(.scroll, 0.1), animated: true)
        try cursor.show(pointer(.click, 0.9), animated: true)
        cursor.hide()
        #expect(!cursor.isShown)
        clock.advance(by: .seconds(5))
        #expect(await staysFalse(for: .milliseconds(50)) { cursor.ripple != nil || cursor.isShown })
    }
}
