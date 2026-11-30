import Testing
@testable import PercolatorUI

/// The job view's arrangement by width (#708): events beside the output where both fit, else stacked with a switch.
@Suite(.timeLimit(.minutes(1))) struct SlotJobDetailLayoutTests {
    @Test func theMacWindowAndPopoverKeepTheColumns() {
        #expect(SlotJobDetailLayout(width: 560) == .split, "the job window's minimum width")
        #expect(SlotJobDetailLayout(width: ContentWidth.slotJobPopover) == .split)
    }

    @Test func anIPhoneStacks() {
        #expect(SlotJobDetailLayout(width: 393) == .stacked)
        #expect(SlotJobDetailLayout(width: 440) == .stacked, "the widest iPhone")
    }

    @Test func theBoundaryIsTheEventsColumnPlusTheNarrowestOutput() {
        let boundary = ContentWidth.slotJobEvents + SlotJobDetailLayout.minOutputWidth
        #expect(SlotJobDetailLayout(width: boundary) == .split)
        #expect(SlotJobDetailLayout(width: boundary - 1) == .stacked)
    }

    @Test func anUnmeasuredWidthSplits() {
        // Before the first geometry pass the width is 0: the Mac's columns, never a flash of the stacked switch there.
        #expect(SlotJobDetailLayout(width: 0) == .split)
    }

    @Test func thePanesAreOutputThenEvents() {
        #expect(SlotJobDetailLayout.Pane.allCases == [.output, .events])
        #expect(SlotJobDetailLayout.Pane.output.title == "Output")
        #expect(SlotJobDetailLayout.Pane.events.title == "Events")
    }
}
