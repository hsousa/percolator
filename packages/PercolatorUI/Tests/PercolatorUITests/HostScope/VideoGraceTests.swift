import Foundation
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct VideoGraceTests {
    @Test func videoRunsForTheGraceAfterTheAppLeavesThenStops() async {
        let clock = ManualClock()
        let grace = VideoGrace(clock: clock)
        #expect(grace.live)
        grace.setForeground(false)
        await clock.waitForSleepers()
        clock.advance(by: VideoGrace.away - .seconds(1))
        #expect(grace.live)
        clock.advance(by: .seconds(1))
        #expect(await waitFor { !grace.live })

        grace.setForeground(true)
        #expect(grace.live)
    }

    @Test func comingBackWithinTheGraceKeepsVideoLive() async {
        let clock = ManualClock()
        let grace = VideoGrace(clock: clock)
        grace.setForeground(false)
        await clock.waitForSleepers()
        grace.setForeground(true)
        clock.advance(by: VideoGrace.away * 2)
        #expect(await staysFalse(for: .milliseconds(100)) { !grace.live })
    }

    /// A second trip to the background starts the grace over.
    @Test func eachTripStartsTheGraceOver() async {
        let clock = ManualClock()
        let grace = VideoGrace(clock: clock)
        grace.setForeground(false)
        await clock.waitForSleepers()
        clock.advance(by: .seconds(20))
        grace.setForeground(true)
        grace.setForeground(false)
        await clock.waitForSleepers()
        clock.advance(by: .seconds(20))
        #expect(grace.live)
        clock.advance(by: .seconds(10))
        #expect(await waitFor { !grace.live })
    }

    /// iOS ran out of background time: the grace ends at once (a suspended app's timer can't fire); in front it changes
    /// nothing.
    @Test func endingTheGraceEarlyStopsVideoOnlyInTheBackground() {
        let grace = VideoGrace(clock: ManualClock())
        grace.endNow()
        #expect(grace.live)
        grace.setForeground(false)
        grace.endNow()
        #expect(!grace.live)
        grace.setForeground(true)
        #expect(grace.live)
    }

    @Test func theGraceIsThirtySeconds() {
        #expect(VideoGrace.away == .seconds(30))
    }
}
