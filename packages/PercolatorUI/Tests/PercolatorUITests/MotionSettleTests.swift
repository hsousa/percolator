import SwiftUI
import Testing
@testable import PercolatorUI

/// #1581: what fingers let go of goes on at their speed, never past its rest.
@Suite(.timeLimit(.minutes(1))) struct MotionSettleTests {
    @Test func theSpeedIsKeptWithinWhatStopsInTime() {
        let slow = Motion.settle(velocity: 0, reduceMotion: false)
        #expect(Motion.settle(velocity: 6, reduceMotion: false) != slow)
        #expect(Motion.settle(velocity: -6, reduceMotion: false) == slow, "away from its rest")
        #expect(Motion.settle(velocity: 900, reduceMotion: false) == Motion.settle(velocity: 18, reduceMotion: false))
        #expect(Motion.settle(velocity: 6, reduceMotion: true) == .easeOut(duration: 0.15))
    }
}
