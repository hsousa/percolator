import Foundation
import Testing
@testable import PercolatorProtocol

/// #666: the one rule for where a tab opens.
@Suite(.timeLimit(.minutes(1))) struct OpeningRegionTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let browserA = Surface.browser(BrowserTabID(host: host, local: "b1"))
    static let browserB = Surface.browser(BrowserTabID(host: host, local: "b2"))
    static let simulatorA = Surface.simulator(SimulatorTabID(host: host, local: "s1"))
    static let simulatorB = Surface.simulator(SimulatorTabID(host: host, local: "s2"))
    static let previewA = Surface.preview(PreviewTabID(host: host, local: "p1"))
    static let previewB = Surface.preview(PreviewTabID(host: host, local: "p2"))

    @Test func everyKindHasItsDefault() {
        #expect(Surface.agent(Self.agent).defaultRegion == .main)
        #expect(Surface.home.defaultRegion == .main)
        #expect(Surface.settings.defaultRegion == .main)
        #expect(Surface.terminal(TerminalID(host: Self.host, local: "t")).defaultRegion == .bottom)
        for surface in [Surface.tasks(Self.agent), .diff, .files, Self.browserA, Self.simulatorA, Self.previewA] {
            #expect(surface.defaultRegion == .side, "\(surface)")
        }
        #expect(Surface.unknown(kind: "newer", id: nil).defaultRegion == .main)
    }

    @Test func aNewTabGoesToItsDefaultOrTheNamedRegion() {
        let layout = SessionLayout(main: [.agent(Self.agent)])
        #expect(layout.openingRegion(for: Self.browserA) == .side)
        #expect(layout.openingRegion(for: .tasks(Self.agent)) == .side)
        #expect(layout.openingRegion(for: Self.browserA, named: .main) == .main)
        #expect(layout.openingRegion(for: .diff, named: .bottom) == .bottom)
    }

    @Test func anOpenTabStaysWhereItIsWhateverIsNamed() {
        let layout = SessionLayout(main: [.agent(Self.agent), .diff], bottom: [Self.browserA])
        #expect(layout.openingRegion(for: .diff) == .main)
        #expect(layout.openingRegion(for: Self.browserA, named: .side) == .bottom)
    }

    /// The person moved the session's browser tabs to side: a new one joins them; a region the caller names still wins
    /// (the person's own New Browser Tab in an empty side panel).
    @Test func aNewTabJoinsItsSiblingsUnlessARegionIsNamed() {
        let layout = SessionLayout(main: [.agent(Self.agent)], side: [Self.browserA])
        #expect(layout.openingRegion(for: Self.browserB) == .side)
        #expect(layout.openingRegion(for: Self.browserB, named: .main) == .main)
        let moved = SessionLayout(main: [.agent(Self.agent)], bottom: [Self.simulatorA, Self.previewA])
        #expect(moved.openingRegion(for: Self.simulatorB) == .bottom)
        #expect(moved.openingRegion(for: Self.previewB) == .bottom)
        // Another kind's tabs are no siblings.
        #expect(moved.openingRegion(for: Self.browserB) == .side)
    }

    /// Siblings split across regions: the default region if it holds some, else the first.
    @Test func splitSiblingsPreferTheDefaultRegion() {
        let third = Surface.browser(BrowserTabID(host: Self.host, local: "b3"))
        let split = SessionLayout(main: [.agent(Self.agent), Self.browserA], side: [Self.browserB])
        #expect(split.siblingRegion(for: third) == .side)
        let noDefault = SessionLayout(main: [.agent(Self.agent), Self.browserA], bottom: [Self.browserB])
        #expect(noDefault.siblingRegion(for: third) == .main)
        #expect(SessionLayout(main: [.agent(Self.agent)]).siblingRegion(for: third) == nil)
    }

    /// #666: an agent that names main on every call (as one did) no longer pulls new pages out of the side region.
    @Test func anAgentsNamedRegionIsDroppedWhileSiblingsAreOpen() {
        let layout = SessionLayout(main: [.agent(Self.agent)], side: [Self.browserA])
        #expect(layout.region(forAgentOpening: Self.browserB, named: .main) == nil)
        #expect(layout.region(forAgentOpening: Self.previewA, named: .main) == .main)
        #expect(layout.region(forAgentOpening: Self.previewA, named: nil) == nil)
    }

    /// Single-instance and per-agent kinds have no siblings: another agent's tasks tab doesn't pull a new one along.
    @Test func onlyMultiTabKindsHaveSiblings() {
        let other = AgentID(host: Self.host, local: "b")
        let layout = SessionLayout(main: [.agent(Self.agent), .tasks(other)])
        #expect(layout.openingRegion(for: .tasks(Self.agent)) == .side)
        let terminals = SessionLayout(main: [.agent(Self.agent)], side: [.terminal(TerminalID(host: Self.host, local: "t1"))])
        #expect(terminals.openingRegion(for: .terminal(TerminalID(host: Self.host, local: "t2"))) == .bottom)
    }
}
