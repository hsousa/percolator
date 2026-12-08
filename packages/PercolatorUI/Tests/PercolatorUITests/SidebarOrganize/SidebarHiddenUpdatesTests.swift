import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1)))
struct SidebarHiddenUpdatesTests {
    @Test func newsOutsideTheViewIsCountedPerSideWithTheNearestAsTarget() {
        let hidden = SidebarHiddenUpdates(
            updates: [.needsInput, .unread, nil, .unread, nil, .unread, .unread], visible: 2..<5)
        #expect(hidden.above == .init(count: 2, needsInput: true, target: 1))
        #expect(hidden.below == .init(count: 2, needsInput: false, target: 5))
    }

    @Test func visibleNewsAndAnUnmeasuredListShowNoHint() {
        let visible = SidebarHiddenUpdates(updates: [nil, .unread, nil], visible: 1..<2)
        #expect(visible.above == nil && visible.below == nil)
        let unmeasured = SidebarHiddenUpdates(updates: [.unread], visible: nil)
        #expect(unmeasured.above == nil && unmeasured.below == nil)
    }

    @Test func aShrunkListNeverReadsPastItsEnd() {
        let hidden = SidebarHiddenUpdates(updates: [.unread], visible: 4..<9)
        #expect(hidden.above == .init(count: 1, needsInput: false, target: 0))
        #expect(hidden.below == nil)
    }
}
