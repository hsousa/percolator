import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// Sidebar drops with nested child rows (#704): reordering inside a run, the drop that detaches, top-level moves that
/// never land inside someone else's run.
@Suite(.timeLimit(.minutes(1))) struct SidebarHierarchyDropTests {
    static let host = HostID(rawValue: "h")
    static let a = ProjectID(host: host, local: "a")
    static let p = SessionID(host: host, local: "p")
    static let c1 = SessionID(host: host, local: "c1")
    static let c2 = SessionID(host: host, local: "c2")
    static let x = SessionID(host: host, local: "x")
    static let y = SessionID(host: host, local: "y")

    /// Flat order: the children sit after x and y, as agent-created sessions do.
    static let layout = SidebarLayout(entries: [.project(a)], sessionOrder: [a: [p, x, y, c1, c2]])

    /// Shown: a, p (c1, c2), x, y.
    static let rows: [SidebarDrop.Slot] = [
        .init(id: .project(a), project: a, group: nil),
        .init(id: .session(p), project: a, group: nil),
        .init(id: .session(c1), project: a, group: nil, parent: p),
        .init(id: .session(c2), project: a, group: nil, parent: p),
        .init(id: .session(x), project: a, group: nil),
        .init(id: .session(y), project: a, group: nil),
    ]

    private func target(_ dragged: SessionID, before: SessionID?) -> SidebarDrop.Target? {
        SidebarDrop.target(dragging: .session(dragged), before: before.map(SidebarRowID.session), rows: Self.rows, layout: Self.layout)
    }

    private func ops(_ dragged: SessionID, before: SessionID?) -> [SidebarOp] {
        SidebarDrop.ops(dragging: .session(dragged), before: before.map(SidebarRowID.session), rows: Self.rows, layout: Self.layout)
    }

    // MARK: Inside the run

    @Test func droppingAChildBelowItsLastSiblingReordersAfterIt() {
        // The pointer is below c2 (before x): c1 goes after c2 in the flat order, whatever follows c2 there.
        #expect(target(Self.c1, before: Self.x) == .session(Self.a, before: nil))
        #expect(ops(Self.c1, before: Self.x) == [.moveSession(Self.a, Self.c1, index: 4)])
    }

    @Test func droppingAChildRightBelowItsParentGoesBeforeItsFirstSibling() {
        #expect(target(Self.c2, before: Self.c1) == .session(Self.a, before: Self.c1))
        #expect(ops(Self.c2, before: Self.c1) == [.moveSession(Self.a, Self.c2, index: 3)])
    }

    @Test func droppingAChildBelowTheParentWithNoOtherSiblingChangesNothing() {
        let rows: [SidebarDrop.Slot] = [
            .init(id: .project(Self.a), project: Self.a, group: nil),
            .init(id: .session(Self.p), project: Self.a, group: nil),
            .init(id: .session(Self.c1), project: Self.a, group: nil, parent: Self.p),
            .init(id: .session(Self.x), project: Self.a, group: nil),
        ]
        #expect(SidebarDrop.target(dragging: .session(Self.c1), before: .session(Self.c1), rows: rows, layout: Self.layout) == nil)
    }

    @Test func aChildDroppedBetweenItsSiblingsFollowsTheSiblingAboveIt() {
        // Three children c1 c2 c3 (flat p, c1, c2, c3): dragging c1 below c2 = before c3.
        let c3 = SessionID(host: Self.host, local: "c3")
        let rows: [SidebarDrop.Slot] = [
            .init(id: .project(Self.a), project: Self.a, group: nil),
            .init(id: .session(Self.p), project: Self.a, group: nil),
            .init(id: .session(Self.c1), project: Self.a, group: nil, parent: Self.p),
            .init(id: .session(Self.c2), project: Self.a, group: nil, parent: Self.p),
            .init(id: .session(c3), project: Self.a, group: nil, parent: Self.p),
        ]
        let layout = SidebarLayout(entries: [.project(Self.a)], sessionOrder: [Self.a: [Self.p, Self.c1, Self.c2, c3]])
        let target = SidebarDrop.target(dragging: .session(Self.c1), before: .session(c3), rows: rows, layout: layout)
        #expect(target == .session(Self.a, before: c3))
    }

    // MARK: Detach drops

    @Test func droppingAChildAboveItsParentDetaches() {
        #expect(target(Self.c1, before: Self.p) == .detach(Self.a, before: Self.p))
        #expect(target(Self.c1, before: Self.p)?.detaches == true)
    }

    @Test func droppingAChildAmongOtherRowsDetachesAtTheDropSpot() {
        #expect(target(Self.c1, before: Self.y) == .detach(Self.a, before: Self.y))
        #expect(target(Self.c1, before: nil) == .detach(Self.a, before: nil))
        #expect(ops(Self.c1, before: Self.y) == [.moveSession(Self.a, Self.c1, index: 2)])
    }

    @Test func insideDropsAreNeverDetaches() {
        #expect(target(Self.c1, before: Self.x)?.detaches == false)
        #expect(target(Self.c2, before: Self.c1)?.detaches == false)
    }

    @Test func aChildDroppedOnAnotherProjectIsStillIgnored() {
        let b = ProjectID(host: Self.host, local: "b")
        let other = SessionID(host: Self.host, local: "o")
        let rows = Self.rows + [
            .init(id: .project(b), project: b, group: nil), .init(id: .session(other), project: b, group: nil),
        ]
        #expect(SidebarDrop.target(dragging: .session(Self.c1), before: .session(other), rows: rows, layout: Self.layout) == nil)
    }

    // MARK: Top-level drops

    @Test func aTopLevelRowDroppedInsideARunLandsAfterTheRun() {
        #expect(target(Self.y, before: Self.c2) == .session(Self.a, before: Self.x))
        #expect(target(Self.y, before: Self.c1) == .session(Self.a, before: Self.x))
        #expect(target(Self.y, before: Self.c1)?.detaches == false)
    }

    @Test func aParentDroppedInsideItsOwnRunChangesNothing() {
        #expect(ops(Self.p, before: Self.c2).isEmpty)
        #expect(ops(Self.p, before: Self.c1).isEmpty)
    }

    @Test func aParentDroppedBelowAnotherRunLandsAfterThatRun() {
        let q = SessionID(host: Self.host, local: "q")
        let qc = SessionID(host: Self.host, local: "qc")
        let rows: [SidebarDrop.Slot] = [
            .init(id: .project(Self.a), project: Self.a, group: nil),
            .init(id: .session(Self.p), project: Self.a, group: nil),
            .init(id: .session(Self.c1), project: Self.a, group: nil, parent: Self.p),
            .init(id: .session(q), project: Self.a, group: nil),
            .init(id: .session(qc), project: Self.a, group: nil, parent: q),
        ]
        let layout = SidebarLayout(entries: [.project(Self.a)], sessionOrder: [Self.a: [Self.p, q, Self.c1, qc]])
        let target = SidebarDrop.target(dragging: .session(Self.p), before: .session(qc), rows: rows, layout: layout)
        #expect(target == .session(Self.a, before: nil))
    }

    @Test func aTopLevelDropBeforeATopLevelRowIsUnchanged() {
        #expect(target(Self.y, before: Self.x) == .session(Self.a, before: Self.x))
        #expect(target(Self.x, before: Self.p) == .session(Self.a, before: Self.p))
    }

    @Test func aSortThatIsNotManualStillDisablesChildDrags() {
        var layout = Self.layout
        layout.sessionSort = .recentActivity
        #expect(SidebarDrop.ops(dragging: .session(Self.c1), before: .session(Self.p), rows: Self.rows, layout: layout).isEmpty)
    }
}
