import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct TabReorderTests {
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
        #expect(ops == [.moveTab(Self.t1, to: .bottom, at: 1), .moveTab(Self.t2, to: .bottom, at: 2)])
    }

    @Test func movingSeveralTabsKeepsTheirOrderAtTheDestination() {
        let ops = TabReorder.ops(moving: [Self.t2.id, Self.t3.id], before: Self.t1.id, in: .bottom, surfaces: Self.all)
        #expect(ops == [.moveTab(Self.t2, to: .bottom, at: 0), .moveTab(Self.t3, to: .bottom, at: 1)])
    }

    @Test func unknownIDsAreIgnored() {
        #expect(TabReorder.ops(moving: ["nope"], before: nil, in: .main, surfaces: Self.all).isEmpty)
    }
}
