import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TabReorderTests {
    static let host = HostID(rawValue: "h")
    static let t1 = Surface.terminal(TerminalID(host: host, local: "1"))
    static let t2 = Surface.terminal(TerminalID(host: host, local: "2"))
    static let t3 = Surface.terminal(TerminalID(host: host, local: "3"))
    static let all = [t1, t2, t3]

    @Test func movingBeforeAnotherTabInsertsAtItsPositionAfterRemovingTheMovedOnes() {
        let ops = TabReorder.ops(moving: [Self.t3.id], before: Self.t1.id, in: .bottom, surfaces: Self.all)
        #expect(ops == [.moveTab(Self.t3, to: .bottom, at: 0)])
        let forward = TabReorder.ops(moving: [Self.t1.id], before: Self.t3.id, in: .bottom, surfaces: Self.all)
        #expect(forward == [.moveTab(Self.t1, to: .bottom, at: 1)])
    }

    @Test func movingToTheEndAppendsInOrder() {
        let ops = TabReorder.ops(moving: [Self.t1.id, Self.t2.id], before: nil, in: .bottom, surfaces: Self.all)
        #expect(ops == [.moveTab(Self.t1, to: .bottom, at: 2), .moveTab(Self.t2, to: .bottom, at: 2)])
    }

    /// The daemon removes the moved tab, then inserts it at the index in what remains (`LayoutEngine`).
    private static func run(_ ops: [LayoutOp], on start: [Surface]) -> [Surface] {
        var list = start
        for case .moveTab(let surface, _, let index) in ops {
            list.removeAll { $0 == surface }
            list.insert(surface, at: min(max(index ?? list.count, 0), list.count))
        }
        return list
    }

    @Test func applyingTheOpsOneByOneProducesTheDroppedOrder() {
        let toEnd = TabReorder.ops(moving: [Self.t1.id, Self.t2.id], before: nil, in: .bottom, surfaces: Self.all)
        #expect(Self.run(toEnd, on: Self.all) == [Self.t3, Self.t1, Self.t2])
        let before = TabReorder.ops(moving: [Self.t2.id, Self.t3.id], before: Self.t1.id, in: .bottom, surfaces: Self.all)
        #expect(Self.run(before, on: Self.all) == [Self.t2, Self.t3, Self.t1])
        let reversed = TabReorder.ops(moving: [Self.t3.id, Self.t1.id], before: Self.t2.id, in: .bottom, surfaces: Self.all)
        #expect(Self.run(reversed, on: Self.all) == [Self.t3, Self.t1, Self.t2])
    }

    @Test func movingSeveralTabsKeepsTheirOrderAtTheDestination() {
        let ops = TabReorder.ops(moving: [Self.t2.id, Self.t3.id], before: Self.t1.id, in: .bottom, surfaces: Self.all)
        #expect(ops == [.moveTab(Self.t2, to: .bottom, at: 0), .moveTab(Self.t3, to: .bottom, at: 1)])
    }

    @Test func aPinnedFirstTabNeverMovesAndNothingLandsBeforeIt() {
        let tabs = [Surface.home] + Self.all
        #expect(TabReorder.ops(moving: [Surface.home.id], before: nil, in: .main, surfaces: tabs, pinned: .home).isEmpty)
        let before = TabReorder.ops(moving: [Self.t3.id], before: Surface.home.id, in: .main, surfaces: tabs, pinned: .home)
        #expect(before == [.moveTab(Self.t3, to: .main, at: 1)])
        #expect(Self.run(before, on: tabs) == [.home, Self.t3, Self.t1, Self.t2])
        let mixed = TabReorder.ops(moving: [Surface.home.id, Self.t2.id], before: Self.t1.id, in: .main, surfaces: tabs, pinned: .home)
        #expect(mixed == [.moveTab(Self.t2, to: .main, at: 1)])
    }

    @Test func unknownIDsAreIgnored() {
        #expect(TabReorder.ops(moving: ["nope"], before: nil, in: .main, surfaces: Self.all).isEmpty)
    }
}
