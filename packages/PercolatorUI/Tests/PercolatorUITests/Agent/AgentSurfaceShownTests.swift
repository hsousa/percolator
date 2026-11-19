import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// ADR 0016, #794: work that finishes after a kept surface was shown another agent (a queued message's Edit, an attach)
/// focuses the composer only while it still shows the agent the work was for.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSurfaceShownTests {
    static let one = AgentID(host: HostID(rawValue: "h"), local: "a")
    static let other = AgentID(host: HostID(rawValue: "h"), local: "b")

    @MainActor final class Box {
        var focused = false
        var binding: Binding<Bool> { Binding(get: { self.focused }, set: { self.focused = $0 }) }
    }

    @Test func aWriteForTheShownAgentLands() {
        let shown = AgentSurfaceShown()
        let box = Box()
        shown.show(Self.one)
        let focus = shown.focus(box.binding, for: Self.one)
        focus.wrappedValue = true
        #expect(box.focused)
        focus.wrappedValue = false
        #expect(!box.focused)
    }

    @Test func aFocusWriteForAnAgentNoLongerShownIsDropped() {
        let shown = AgentSurfaceShown()
        let box = Box()
        shown.show(Self.one)
        let focus = shown.focus(box.binding, for: Self.one) // what a task begun on the first agent captured
        shown.show(Self.other)
        focus.wrappedValue = true
        #expect(!box.focused)
        box.focused = true
        #expect(focus.wrappedValue, "reads still pass: the field shows the one focus there is")
        focus.wrappedValue = false
        #expect(!box.focused, "a loss always lands: the field reports its own resign through whichever binding it holds")
        shown.show(Self.one)
        focus.wrappedValue = true
        #expect(box.focused, "the agent is shown again: its writes land")
    }

    /// The focus restore: the first one, and one on the same agent (the view shown again, its field just re-attached),
    /// waits for the field; a switch of a kept surface to another agent doesn't (its field is in the window).
    @Test func onlyAnotherAgentOnAnAttachedSurfaceRestoresAtOnce() {
        let shown = AgentSurfaceShown()
        #expect(!shown.restoring(Self.one), "the first restore waits")
        #expect(!shown.restoring(Self.one), "the same agent again: the view reappeared")
        #expect(shown.restoring(Self.other), "another agent: a switch")
        #expect(shown.restoring(Self.one))
    }

    @Test func nothingShownYetLetsAWriteLand() {
        let shown = AgentSurfaceShown()
        let box = Box()
        shown.focus(box.binding, for: Self.one).wrappedValue = true
        #expect(box.focused)
    }
}
