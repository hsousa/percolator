import Testing
@testable import PercolatorUI

/// The pending-request card's body cap (#583): a share of the agent surface, split between the requests waiting at once,
/// with a floor; none before the surface is measured.
@Suite(.timeLimit(.minutes(1))) struct PendingRequestLayoutTests {
    @Test func theBodyCapIsAShareOfTheSurface() {
        #expect(PendingRequestLayout.bodyMaxHeight(surfaceHeight: 1000, requests: 1) == 1000 * PendingRequestLayout.surfaceFraction)
    }

    @Test func requestsWaitingAtOnceSplitTheShare() {
        let one = PendingRequestLayout.bodyMaxHeight(surfaceHeight: 1000, requests: 1) ?? 0
        #expect(PendingRequestLayout.bodyMaxHeight(surfaceHeight: 1000, requests: 2) == one / 2)
    }

    @Test func noRequestsCountAsOne() {
        #expect(PendingRequestLayout.bodyMaxHeight(surfaceHeight: 1000, requests: 0)
            == PendingRequestLayout.bodyMaxHeight(surfaceHeight: 1000, requests: 1))
    }

    @Test func aShortSurfaceStillGetsTheMinimumBody() {
        #expect(PendingRequestLayout.bodyMaxHeight(surfaceHeight: 100, requests: 1) == PendingRequestLayout.minimumBodyHeight)
        #expect(PendingRequestLayout.bodyMaxHeight(surfaceHeight: 1000, requests: 9) == PendingRequestLayout.minimumBodyHeight)
    }

    @Test func anUnmeasuredSurfaceCapsNothing() {
        #expect(PendingRequestLayout.bodyMaxHeight(surfaceHeight: 0, requests: 1) == nil)
        #expect(PendingRequestLayout.bodyMaxHeight(surfaceHeight: -5, requests: 1) == nil)
    }

    @Test func theApprovalCapIsTheSmallerOfItsOwnAndTheBodys() {
        #expect(PendingRequestLayout.approvalMaxHeight(bodyMaxHeight: nil) == PendingRequestLayout.approvalHeight)
        #expect(PendingRequestLayout.approvalMaxHeight(bodyMaxHeight: 1000) == PendingRequestLayout.approvalHeight)
        #expect(PendingRequestLayout.approvalMaxHeight(bodyMaxHeight: 50) == 50)
    }

    /// Two answers beside each other on a phone: equal halves cut a long title's (#1604).
    @Test func buttonsShareOnlyTheWidthLeftOver() {
        #expect(FilledRow.widths([180, 60], spacing: 10, in: 320) == [215, 95])
        #expect(FilledRow.widths([60], spacing: 10, in: 320) == [320])
        #expect(FilledRow.widths([180, 60], spacing: 10, in: 200) == [180, 60])
        #expect(FilledRow.widths([180, 60], spacing: 10, in: nil) == [180, 60])
        #expect(FilledRow.widths([], spacing: 10, in: 320).isEmpty)
    }
}
