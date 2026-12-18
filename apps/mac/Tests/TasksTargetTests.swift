import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct TasksTargetTests {
    static let host = HostID(rawValue: "h")
    static let first = AgentID(host: host, local: "a1")
    static let second = AgentID(host: host, local: "a2")

    /// #666: View tasks opens beside the transcript, showing a collapsed side region.
    @Test func aTabThatIsNotOpenIsOpenedInSide() {
        let surface = Surface.tasks(Self.first)
        let shown = [LayoutOp.openTab(surface, in: .side, at: nil), .setCollapsed(.side, false)]
        #expect(TabOpening.ops(for: surface, in: SessionLayout(main: [.agent(Self.first)])) == shown)
        // Another agent's Tasks tab does not count.
        #expect(TabOpening.ops(for: surface, in: SessionLayout(main: [.tasks(Self.second)])) == shown)
        #expect(TabOpening.ops(for: surface, in: SessionLayout(main: [.agent(Self.first)], sideCollapsed: false)) == [.openTab(surface, in: .side, at: nil)])
    }

    /// #666: Diff and Files open in side; Settings stays in main.
    @Test func eachKindOpensInItsDefaultRegion() {
        let layout = SessionLayout(main: [.agent(Self.first)])
        #expect(TabOpening.ops(for: .diff, in: layout) == [.openTab(.diff, in: .side, at: nil), .setCollapsed(.side, false)])
        #expect(TabOpening.ops(for: .files, in: layout) == [.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)])
        #expect(TabOpening.ops(for: .settings, in: layout) == [.openTab(.settings, in: .main, at: nil)])
    }

    /// #666: a Diff the person moved to main stays there (was: `openTab(.diff, in: .main)` pulled it back from anywhere).
    @Test func anOpenDiffStaysWhereThePersonPutIt() {
        #expect(TabOpening.ops(for: .diff, in: SessionLayout(main: [.agent(Self.first), .diff])).isEmpty)
        #expect(TabOpening.ops(for: .diff, in: SessionLayout(main: [.agent(Self.first)], side: [.diff], sideCollapsed: true)) == [.setCollapsed(.side, false)])
    }

    /// #1428: Open…'s destination places a new tab; an open one still stays where it is.
    @Test func aNamedRegionPlacesANewTabButNeverMovesAnOpenOne() {
        let layout = SessionLayout(main: [.agent(Self.first)])
        #expect(TabOpening.ops(for: .files, in: layout, named: .main) == [.openTab(.files, in: .main, at: nil)])
        #expect(TabOpening.ops(for: .diff, in: layout, named: .bottom) == [.openTab(.diff, in: .bottom, at: nil)])
        #expect(TabOpening.ops(for: .diff, in: SessionLayout(main: [.agent(Self.first)], side: [.diff], sideCollapsed: false), named: .main).isEmpty)
    }

    @Test func anOpenTabNeedsNothingUnlessItsRegionIsCollapsed() {
        let surface = Surface.tasks(Self.first)
        #expect(TabOpening.ops(for: surface, in: SessionLayout(main: [surface])).isEmpty)
        #expect(TabOpening.ops(for: surface, in: SessionLayout(bottom: [surface], bottomCollapsed: false)).isEmpty)
        #expect(TabOpening.ops(for: surface, in: SessionLayout(bottom: [surface], bottomCollapsed: true)) == [.setCollapsed(.bottom, false)])
        #expect(TabOpening.ops(for: surface, in: SessionLayout(side: [surface], sideCollapsed: true)) == [.setCollapsed(.side, false)])
    }

}
