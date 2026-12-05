import Testing
@testable import PercolatorUI

/// #200: Tab and Shift-Tab walk a drawn row's enabled toolbar buttons, then leave the row.
@Suite(.timeLimit(.minutes(1))) struct MessageToolbarKeyFocusTests {
    typealias Focus = MessageToolbarKeyFocus
    static let ids = ["copy", "fork", "edit"]

    @Test func tabEntersAtTheFirstButtonAndShiftTabAtTheLast() {
        #expect(Focus.entry(Self.ids, forward: true) == "copy")
        #expect(Focus.entry(Self.ids, forward: false) == "edit")
        #expect(Focus.step(from: nil, in: Self.ids, forward: true) == .focus("copy"))
        #expect(Focus.step(from: nil, in: Self.ids, forward: false) == .focus("edit"))
    }

    @Test func tabWalksForwardThenLeaves() {
        #expect(Focus.step(from: "copy", in: Self.ids, forward: true) == .focus("fork"))
        #expect(Focus.step(from: "fork", in: Self.ids, forward: true) == .focus("edit"))
        #expect(Focus.step(from: "edit", in: Self.ids, forward: true) == .leave)
    }

    @Test func shiftTabWalksBackThenLeaves() {
        #expect(Focus.step(from: "edit", in: Self.ids, forward: false) == .focus("fork"))
        #expect(Focus.step(from: "copy", in: Self.ids, forward: false) == .leave)
    }

    @Test func aRowWithNoEnabledButtonIsLeftAtOnce() {
        #expect(Focus.entry([], forward: true) == nil)
        #expect(Focus.step(from: nil, in: [], forward: true) == .leave)
        #expect(Focus.step(from: "copy", in: [], forward: false) == .leave)
    }

    /// A focused button that became disabled (or went away) is no anchor: focus enters the row afresh.
    @Test func aButtonNoLongerEnabledEntersAfresh() {
        #expect(Focus.step(from: "retry", in: Self.ids, forward: true) == .focus("copy"))
        #expect(Focus.step(from: "retry", in: Self.ids, forward: false) == .focus("edit"))
    }
}
