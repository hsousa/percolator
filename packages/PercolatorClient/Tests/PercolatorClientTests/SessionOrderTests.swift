import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `SessionOrder` (#627): sorted by creation then id; a move whose `old` isn't at its slot reports it and changes nothing.
@Suite(.timeLimit(.minutes(1))) struct SessionOrderTests {
    static let project = Fixtures.project()

    @Test func sortingOrdersByCreationThenID() {
        let b = Fixtures.session("b", in: Self.project, created: 1)
        let a = Fixtures.session("a", in: Self.project, created: 1)
        let early = Fixtures.session("z", in: Self.project, created: 0)
        #expect(SessionOrder(sorting: [b, a, early]).sessions.map(\.name) == ["z", "a", "b"])
    }

    @Test func aMoveOfASessionItDoesNotHoldReportsOutOfStepAndChangesNothing() {
        let a = Fixtures.session("a", in: Self.project, created: 1)
        let stranger = Fixtures.session("x", in: Self.project, created: 5)
        var order = SessionOrder(sorting: [a])
        var renamed = stranger
        renamed.name = "renamed"
        let movedStranger = order.move(from: stranger, to: renamed)
        let removedUnknown = order.move(from: Fixtures.session("0", in: Self.project, created: 1), to: nil)
        #expect(!movedStranger)
        #expect(!removedUnknown)
        #expect(order.sessions == [a])
        let inserted = order.move(from: nil, to: stranger)
        #expect(inserted)
        #expect(order.sessions == [a, stranger])
    }
}
