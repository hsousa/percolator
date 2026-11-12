import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct SidebarHoverTests {
    @Test func leavingAHeaderClearsOnlyThatHeader() {
        let host = HostID(rawValue: "mac")
        let first = ProjectID(host: host, local: "a")
        let second = ProjectID(host: host, local: "b")
        var hover = SidebarHover()
        #expect(!hover.isHovering(first))
        hover.set(first, hovering: true)
        #expect(hover.isHovering(first))
        // The pointer moves to the next header: its enter can beat the first one's exit.
        hover.set(second, hovering: true)
        hover.set(first, hovering: false)
        #expect(hover.isHovering(second))
        #expect(!hover.isHovering(first))
        hover.set(second, hovering: false)
        #expect(hover.header == nil)
    }
}
