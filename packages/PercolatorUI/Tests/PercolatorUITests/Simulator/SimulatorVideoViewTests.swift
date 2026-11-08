#if os(macOS)
import AppKit
import QuartzCore
import Synchronization
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorVideoViewTests {
    @Test func degreesSnapToClockwiseQuarterTurns() {
        #expect([0, 90, 180, 270, 360, -90, 89, 44, 46, 315].map(RotatedLayerHostView.quarterTurns) == [0, 1, 2, 3, 0, 3, 1, 0, 1, 0])
    }

    @Test func aQuarterTurnSwapsTheContentSizeAndCentresIt() {
        let content = CALayer()
        let view = RotatedLayerHostView(content: content)
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        view.layout()
        #expect(content.bounds.size == CGSize(width: 300, height: 200))
        view.degrees = 90
        view.layout()
        #expect(content.bounds.size == CGSize(width: 200, height: 300))
        #expect(content.position == CGPoint(x: 150, y: 100))
        #expect(content.frame.size.width.rounded() == 300, "rotated content fills the view")
        let angle = atan2(content.affineTransform().b, content.affineTransform().a)
        #expect(abs(angle + .pi / 2) < 0.0001, "clockwise on a y-up layer")
    }

    @Test func theCoordinatorForwardsToTheCurrentRingReplacedClosure() {
        let calls = Mutex<[String]>([])
        let coordinator = SimulatorRingView.Coordinator()
        coordinator.ringReplaced()
        coordinator.onRingReplaced = { calls.withLock { $0.append("first") } }
        coordinator.ringReplaced()
        // updateNSView swaps the closure; the renderer (which only knows the coordinator) reaches the new one.
        coordinator.onRingReplaced = { calls.withLock { $0.append("second") } }
        coordinator.ringReplaced()
        #expect(calls.withLock { $0 } == ["first", "second"])
    }

    @Test func theCoordinatorForwardsToTheCurrentRingLostClosure() {
        let calls = Mutex<[String]>([])
        let coordinator = SimulatorRingView.Coordinator()
        coordinator.ringLost()
        coordinator.onRingLost = { calls.withLock { $0.append("first") } }
        coordinator.ringLost()
        coordinator.onRingLost = { calls.withLock { $0.append("second") } }
        coordinator.ringLost()
        coordinator.ringReplaced()
        #expect(calls.withLock { $0 } == ["first", "second"])
    }

    /// The owner rebinds after EVERY re-attach (#290): a new generation under the same ring name rebinds too.
    @Test func theRingRebindsOnANewNameOrANewGeneration() {
        let coordinator = SimulatorRingView.Coordinator()
        #expect(coordinator.take(ringName: "/r", generation: 1))
        #expect(!coordinator.take(ringName: "/r", generation: 1))
        #expect(coordinator.take(ringName: "/r", generation: 2), "same name, new attach")
        #expect(coordinator.take(ringName: "/s", generation: 2), "new name")
        #expect(!coordinator.take(ringName: "/s", generation: 2))
    }
}
#endif
