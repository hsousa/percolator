import CoreGraphics
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1)))
struct TouchGestureTrackerTests {
    /// Identity mapping inside 0...100 (scaled to 0...1); outside = nil unless clamping.
    private func tracker() -> TouchGestureTracker {
        TouchGestureTracker { point, clamping in
            let inside = (0...100).contains(point.x) && (0...100).contains(point.y)
            guard inside || clamping else { return nil }
            return CGPoint(x: min(max(point.x, 0), 100) / 100, y: min(max(point.y, 0), 100) / 100)
        }
    }

    @Test func oneFingerIsADownMovesAndAnUp() {
        var tracker = tracker()
        tracker.isEnabled = true
        #expect(tracker.began(id: 1, at: CGPoint(x: 10, y: 20)) == [.pointer(.down, CGPoint(x: 0.1, y: 0.2))])
        #expect(tracker.isTracking)
        #expect(tracker.moved([1: CGPoint(x: 50, y: 50)]) == [.pointer(.move, CGPoint(x: 0.5, y: 0.5))])
        #expect(tracker.ended(id: 1, at: CGPoint(x: 60, y: 50)) == [.pointer(.up, CGPoint(x: 0.6, y: 0.5))])
        #expect(!tracker.isTracking)
    }

    @Test func aDragLeavingThePictureClampsAndAnUpOutsideKeepsTheEdge() {
        var tracker = tracker()
        tracker.isEnabled = true
        _ = tracker.began(id: 1, at: CGPoint(x: 90, y: 50))
        #expect(tracker.moved([1: CGPoint(x: 150, y: 50)]) == [.pointer(.move, CGPoint(x: 1, y: 0.5))])
        #expect(tracker.ended(id: 1, at: CGPoint(x: 200, y: 50)) == [.pointer(.up, CGPoint(x: 1, y: 0.5))])
    }

    @Test func aTouchDownOutsideThePictureStartsNothing() {
        var tracker = tracker()
        tracker.isEnabled = true
        #expect(tracker.began(id: 1, at: CGPoint(x: 150, y: 50)).isEmpty)
        #expect(tracker.moved([1: CGPoint(x: 50, y: 50)]).isEmpty)
        #expect(tracker.ended(id: 1, at: CGPoint(x: 50, y: 50)).isEmpty)
    }

    @Test func disabledOrSettlingStartsNothingButAnOpenDragStillEnds() {
        var tracker = tracker()
        #expect(tracker.began(id: 1, at: CGPoint(x: 10, y: 10)).isEmpty)
        #expect(tracker.ended(id: 1, at: CGPoint(x: 10, y: 10)).isEmpty)
        tracker.isEnabled = true
        tracker.isSettling = true
        #expect(tracker.began(id: 2, at: CGPoint(x: 10, y: 10)).isEmpty)
        #expect(tracker.ended(id: 2, at: CGPoint(x: 10, y: 10)).isEmpty)
        tracker.isSettling = false
        _ = tracker.began(id: 3, at: CGPoint(x: 10, y: 10))
        tracker.isEnabled = false
        #expect(tracker.moved([3: CGPoint(x: 20, y: 10)]) == [.pointer(.move, CGPoint(x: 0.2, y: 0.1))])
        #expect(tracker.ended(id: 3, at: CGPoint(x: 30, y: 10)) == [.pointer(.up, CGPoint(x: 0.3, y: 0.1))])
    }

    @Test func aSecondFingerLiftsTheTouchAndPinchesFromThenOn() {
        var tracker = tracker()
        tracker.isEnabled = true
        _ = tracker.began(id: 1, at: CGPoint(x: 40, y: 50))
        _ = tracker.moved([1: CGPoint(x: 45, y: 50)])
        // The device never sees two fingers: the first one lifts where it was.
        #expect(tracker.began(id: 2, at: CGPoint(x: 65, y: 50)) == [.pointer(.cancel, CGPoint(x: 0.45, y: 0.5))])
        // Spread from 20 to 40 apart around the same midpoint: twice as large, no pan.
        #expect(tracker.moved([1: CGPoint(x: 35, y: 50), 2: CGPoint(x: 75, y: 50)])
                == [.magnify(2, CGPoint(x: 55, y: 50))])
        // Both move right by 10: a pan only.
        #expect(tracker.moved([1: CGPoint(x: 45, y: 50), 2: CGPoint(x: 85, y: 50)]) == [.pan(CGSize(width: 10, height: 0))])
        // Lifting one finger ends the pinch; the other one never becomes a touch again.
        #expect(tracker.ended(id: 2, at: CGPoint(x: 85, y: 50)).isEmpty)
        #expect(tracker.moved([1: CGPoint(x: 10, y: 10)]).isEmpty)
        #expect(tracker.ended(id: 1, at: CGPoint(x: 10, y: 10)).isEmpty)
        #expect(!tracker.isTracking)
        // A fresh single touch works again.
        #expect(tracker.began(id: 3, at: CGPoint(x: 10, y: 10)) == [.pointer(.down, CGPoint(x: 0.1, y: 0.1))])
    }

    /// Two fingers landing in one event are a pinch from the start: the device never sees a tap.
    @Test func twoFingersInOneEventPinchWithoutATouch() {
        var tracker = tracker()
        tracker.isEnabled = true
        #expect(tracker.began([1: CGPoint(x: 40, y: 50), 2: CGPoint(x: 60, y: 50)]).isEmpty)
        #expect(tracker.isTracking)
        #expect(tracker.moved([1: CGPoint(x: 30, y: 50), 2: CGPoint(x: 70, y: 50)]) == [.magnify(2, CGPoint(x: 50, y: 50))])
        #expect(tracker.ended(id: 1, at: CGPoint(x: 30, y: 50)).isEmpty)
        #expect(tracker.ended(id: 2, at: CGPoint(x: 70, y: 50)).isEmpty)
        #expect(!tracker.isTracking)
        // One finger in a batch is an ordinary touch.
        #expect(tracker.began([3: CGPoint(x: 10, y: 10)]) == [.pointer(.down, CGPoint(x: 0.1, y: 0.1))])
    }

    @Test func aPinchStartsEvenWhenDisabled() {
        var tracker = tracker()
        _ = tracker.began(id: 1, at: CGPoint(x: 40, y: 50))
        _ = tracker.began(id: 2, at: CGPoint(x: 60, y: 50))
        #expect(tracker.moved([1: CGPoint(x: 30, y: 50), 2: CGPoint(x: 70, y: 50)]) == [.magnify(2, CGPoint(x: 50, y: 50))])
    }

    @Test func aThirdFingerChangesNothing() {
        var tracker = tracker()
        tracker.isEnabled = true
        _ = tracker.began(id: 1, at: CGPoint(x: 40, y: 50))
        _ = tracker.began(id: 2, at: CGPoint(x: 60, y: 50))
        #expect(tracker.began(id: 3, at: CGPoint(x: 10, y: 10)).isEmpty)
        #expect(tracker.moved([3: CGPoint(x: 20, y: 10)]).isEmpty)
        #expect(tracker.moved([1: CGPoint(x: 30, y: 50), 2: CGPoint(x: 70, y: 50)]) == [.magnify(2, CGPoint(x: 50, y: 50))])
    }

    @Test func fingersOnTopOfEachOtherNeverMagnifyByInfinity() {
        var tracker = tracker()
        _ = tracker.began(id: 1, at: CGPoint(x: 50, y: 50))
        _ = tracker.began(id: 2, at: CGPoint(x: 50, y: 50))
        #expect(tracker.moved([1: CGPoint(x: 40, y: 50), 2: CGPoint(x: 60, y: 50)]).isEmpty)
        #expect(tracker.moved([1: CGPoint(x: 30, y: 50), 2: CGPoint(x: 70, y: 50)]) == [.magnify(2, CGPoint(x: 50, y: 50))])
    }

    @Test func cancellingLiftsAnOpenTouchAtItsLastPoint() {
        var tracker = tracker()
        tracker.isEnabled = true
        _ = tracker.began(id: 1, at: CGPoint(x: 10, y: 10))
        _ = tracker.moved([1: CGPoint(x: 20, y: 10)])
        #expect(tracker.cancelAll() == [.pointer(.cancel, CGPoint(x: 0.2, y: 0.1))])
        #expect(!tracker.isTracking)
        #expect(tracker.cancelAll().isEmpty)
    }
}
