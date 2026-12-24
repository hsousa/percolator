import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SidebarReorderTests {
    static func project(_ name: String) -> ProjectID { ProjectID(host: Fixtures.host, local: "p-\(name)") }
    static func session(_ name: String) -> SessionID { SessionID(host: Fixtures.host, local: "s-\(name)") }
    static let a = project("a"), b = project("b"), c = project("c"), d = project("d"), e = project("e")
    static let g1 = GroupID(host: Fixtures.host, local: "g1"), g2 = GroupID(host: Fixtures.host, local: "g2")
    static let s1 = session("1"), s2 = session("2"), s3 = session("3")

    /// a, G1 [b, c], d, G2 [e]; alpha's sessions 1, 2, 3.
    static let layout = SidebarLayout(
        entries: [
            .project(a),
            .group(SidebarGroup(id: g1, name: "G1", projectIDs: [b, c])),
            .project(d),
            .group(SidebarGroup(id: g2, name: "G2", projectIDs: [e])),
        ],
        sessionOrder: [a: [s1, s2, s3]]
    )

    /// What the daemon does with the ops (remove, then insert at the clamped index), for checking the result.
    static func applied(_ ops: [SidebarOp], to layout: SidebarLayout) -> SidebarLayout {
        var result = layout
        for op in ops {
            switch op {
            case .moveProject(let id, let group, let index, _):
                result.entries = result.entries.compactMap { entry in
                    switch entry {
                    case .project(let project): return project == id ? nil : entry
                    case .group(var g):
                        g.projectIDs.removeAll { $0 == id }
                        return .group(g)
                    }
                }
                if let group, let at = result.entries.firstIndex(where: { if case .group(let g) = $0 { g.id == group } else { false } }),
                   case .group(var g) = result.entries[at] {
                    g.projectIDs.insert(id, at: min(max(index, 0), g.projectIDs.count))
                    result.entries[at] = .group(g)
                } else {
                    result.entries.insert(.project(id), at: min(max(index, 0), result.entries.count))
                }
            case .moveGroup(let id, let index, _):
                guard let at = result.entries.firstIndex(where: { if case .group(let g) = $0 { g.id == id } else { false } }) else { continue }
                let entry = result.entries.remove(at: at)
                result.entries.insert(entry, at: min(max(index, 0), result.entries.count))
            case .moveSession(let project, let id, let index):
                var order = result.sessionOrder[project] ?? []
                order.removeAll { $0 == id }
                order.insert(id, at: min(max(index, 0), order.count))
                result.sessionOrder[project] = order
            default: Issue.record("unexpected op \(op)")
            }
        }
        return result
    }

    /// A top-level group target (matched by id).
    static func header(_ id: GroupID) -> SidebarEntry { .group(SidebarGroup(id: id, name: "")) }

    // MARK: projects

    @Test func aProjectDraggedIntoAGroupBeforeAMember() {
        let ops = SidebarReorder.ops(moveProject: Self.a, toGroup: Self.g1, beforeInGroup: Self.c, in: Self.layout)
        #expect(ops == [.moveProject(Self.a, group: Self.g1, index: 1)])
        #expect(Self.applied(ops, to: Self.layout).projectIDs == [Self.b, Self.a, Self.c, Self.d, Self.e])
    }

    @Test func aProjectDroppedAtTheEndOfAGroup() {
        let ops = SidebarReorder.ops(moveProject: Self.d, toGroup: Self.g1, beforeInGroup: nil, in: Self.layout)
        #expect(ops == [.moveProject(Self.d, group: Self.g1, index: 2)])
        // A target that is not in that group also means its end.
        #expect(SidebarReorder.ops(moveProject: Self.d, toGroup: Self.g1, beforeInGroup: Self.e, in: Self.layout) == ops)
    }

    @Test func aMemberDroppedBeforeAnotherMemberOfItsGroup() {
        let ops = SidebarReorder.ops(moveProject: Self.c, toGroup: Self.g1, beforeInGroup: Self.b, in: Self.layout)
        #expect(ops == [.moveProject(Self.c, group: Self.g1, index: 0)])
        #expect(Self.applied(ops, to: Self.layout).projectIDs == [Self.a, Self.c, Self.b, Self.d, Self.e])
    }

    @Test func aProjectDraggedOutOfAGroupToTheTopLevel() {
        let ops = SidebarReorder.ops(moveProject: Self.c, toTopLevelBefore: .project(Self.d), in: Self.layout)
        #expect(ops == [.moveProject(Self.c, group: nil, index: 2)])
        let result = Self.applied(ops, to: Self.layout)
        #expect(result.entries[2] == .project(Self.c))
        #expect(result.projectIDs == [Self.a, Self.b, Self.c, Self.d, Self.e])
        // To the end of the top level.
        #expect(SidebarReorder.ops(moveProject: Self.c, toTopLevelBefore: nil, in: Self.layout) == [.moveProject(Self.c, group: nil, index: 4)])
    }

    @Test func aTopLevelProjectDroppedBeforeAGroupHeader() {
        let ops = SidebarReorder.ops(moveProject: Self.a, toTopLevelBefore: Self.header(Self.g2), in: Self.layout)
        #expect(ops == [.moveProject(Self.a, group: nil, index: 2)])
        let result = Self.applied(ops, to: Self.layout)
        #expect(result.entries[2] == .project(Self.a))
        #expect(result.projectIDs == [Self.b, Self.c, Self.d, Self.a, Self.e])
        // Before the first group, from further down.
        let up = SidebarReorder.ops(moveProject: Self.d, toTopLevelBefore: Self.header(Self.g1), in: Self.layout)
        #expect(up == [.moveProject(Self.d, group: nil, index: 1)])
        #expect(Self.applied(up, to: Self.layout).projectIDs == [Self.a, Self.d, Self.b, Self.c, Self.e])
    }

    @Test func aGroupMemberDroppedBeforeAGroupHeaderLeavesItsGroup() {
        let ops = SidebarReorder.ops(moveProject: Self.c, toTopLevelBefore: Self.header(Self.g2), in: Self.layout)
        #expect(ops == [.moveProject(Self.c, group: nil, index: 3)])
        let result = Self.applied(ops, to: Self.layout)
        #expect(result.entries[3] == .project(Self.c))
        #expect(result.entries[1] == .group(SidebarGroup(id: Self.g1, name: "G1", projectIDs: [Self.b])))
        // Dropped before its own group's header: out of the group, just above it.
        let above = SidebarReorder.ops(moveProject: Self.b, toTopLevelBefore: Self.header(Self.g1), in: Self.layout)
        #expect(above == [.moveProject(Self.b, group: nil, index: 1)])
    }

    @Test func topLevelIndexMathCountsWhatRemainsAfterTheProjectLeaves() {
        // a moves before d: once a is removed, d sits at index 1 (not 2, its index in the layout as given).
        let layout = SidebarLayout(entries: [.project(Self.a), .project(Self.b), .project(Self.d)])
        let ops = SidebarReorder.ops(moveProject: Self.a, toTopLevelBefore: .project(Self.d), in: layout)
        #expect(ops == [.moveProject(Self.a, group: nil, index: 1)])
        #expect(Self.applied(ops, to: layout).projectIDs == [Self.b, Self.a, Self.d])
    }

    @Test func withinAGroupIndexMathCountsWhatRemains() {
        let layout = SidebarLayout(entries: [.group(SidebarGroup(id: Self.g1, name: "G1", projectIDs: [Self.a, Self.b, Self.c]))])
        let ops = SidebarReorder.ops(moveProject: Self.a, toGroup: Self.g1, beforeInGroup: Self.c, in: layout)
        #expect(ops == [.moveProject(Self.a, group: Self.g1, index: 1)])
        #expect(Self.applied(ops, to: layout).projectIDs == [Self.b, Self.a, Self.c])
    }

    @Test func aProjectDroppedWhereItIsIsNoOp() {
        #expect(SidebarReorder.ops(moveProject: Self.b, toGroup: Self.g1, beforeInGroup: Self.c, in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveProject: Self.b, toGroup: Self.g1, beforeInGroup: Self.b, in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveProject: Self.c, toGroup: Self.g1, beforeInGroup: nil, in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveProject: Self.a, toTopLevelBefore: .project(Self.d), in: SidebarLayout(entries: [.project(Self.a), .project(Self.d)])).isEmpty)
        // Before the group that already follows it.
        #expect(SidebarReorder.ops(moveProject: Self.a, toTopLevelBefore: Self.header(Self.g1), in: Self.layout).isEmpty)
        // Before itself (top level).
        #expect(SidebarReorder.ops(moveProject: Self.a, toTopLevelBefore: .project(Self.a), in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveProject: Self.d, toTopLevelBefore: .project(Self.d), in: Self.layout).isEmpty)
    }

    @Test func anUnknownTopLevelTargetMeansTheEnd() {
        let gone = GroupID(host: Fixtures.host, local: "gone")
        #expect(SidebarReorder.ops(moveProject: Self.a, toTopLevelBefore: Self.header(gone), in: Self.layout) == [.moveProject(Self.a, group: nil, index: 3)])
        #expect(SidebarReorder.ops(moveProject: Self.a, toTopLevelBefore: .project(Self.project("zz")), in: Self.layout) == [.moveProject(Self.a, group: nil, index: 3)])
        // A project inside a group is not a top-level target.
        #expect(SidebarReorder.ops(moveProject: Self.a, toTopLevelBefore: .project(Self.b), in: Self.layout) == [.moveProject(Self.a, group: nil, index: 3)])
    }

    @Test func aProjectDroppedOnAnUnknownGroupOrUnknownProjectIsNoOp() {
        let gone = GroupID(host: Fixtures.host, local: "gone")
        #expect(SidebarReorder.ops(moveProject: Self.a, toGroup: gone, beforeInGroup: nil, in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveProject: Self.project("zz"), toTopLevelBefore: nil, in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveProject: Self.project("zz"), toGroup: Self.g1, beforeInGroup: nil, in: Self.layout).isEmpty)
    }

    // MARK: groups

    @Test func aGroupMovesBeforeAnotherGroup() {
        let ops = SidebarReorder.ops(moveGroup: Self.g2, before: Self.header(Self.g1), in: Self.layout)
        #expect(ops == [.moveGroup(Self.g2, index: 1)])
        let result = Self.applied(ops, to: Self.layout)
        #expect(result.projectIDs == [Self.a, Self.e, Self.b, Self.c, Self.d])
    }

    @Test func aGroupMovesBeforeALooseProject() {
        let ops = SidebarReorder.ops(moveGroup: Self.g2, before: .project(Self.d), in: Self.layout)
        #expect(ops == [.moveGroup(Self.g2, index: 2)])
        #expect(Self.applied(ops, to: Self.layout).projectIDs == [Self.a, Self.b, Self.c, Self.e, Self.d])
    }

    @Test func aGroupMovesToIndexZeroWhenTheFirstEntryIsAProject() {
        let ops = SidebarReorder.ops(moveGroup: Self.g1, before: .project(Self.a), in: Self.layout)
        #expect(ops == [.moveGroup(Self.g1, index: 0)])
        let result = Self.applied(ops, to: Self.layout)
        #expect(result.entries.first == Self.layout.entries[1])
        #expect(result.projectIDs == [Self.b, Self.c, Self.a, Self.d, Self.e])
    }

    @Test func aGroupMovesToTheEndCountingWhatRemains() {
        let ops = SidebarReorder.ops(moveGroup: Self.g1, before: nil, in: Self.layout)
        #expect(ops == [.moveGroup(Self.g1, index: 3)])
        #expect(Self.applied(ops, to: Self.layout).projectIDs == [Self.a, Self.d, Self.e, Self.b, Self.c])
        // G1 before G2: removed G1 leaves G2 at 2.
        #expect(SidebarReorder.ops(moveGroup: Self.g1, before: Self.header(Self.g2), in: Self.layout) == [.moveGroup(Self.g1, index: 2)])
    }

    @Test func aGroupDroppedWhereItIsIsNoOp() {
        #expect(SidebarReorder.ops(moveGroup: Self.g1, before: Self.header(Self.g1), in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveGroup: Self.g2, before: nil, in: Self.layout).isEmpty)
        // Before the project that already follows it.
        #expect(SidebarReorder.ops(moveGroup: Self.g1, before: .project(Self.d), in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveGroup: GroupID(host: Fixtures.host, local: "gone"), before: nil, in: Self.layout).isEmpty)
    }

    @Test func aGroupDroppedOnAnUnknownTargetMeansTheEnd() {
        let gone = GroupID(host: Fixtures.host, local: "gone")
        #expect(SidebarReorder.ops(moveGroup: Self.g1, before: Self.header(gone), in: Self.layout) == [.moveGroup(Self.g1, index: 3)])
        #expect(SidebarReorder.ops(moveGroup: Self.g1, before: .project(Self.project("zz")), in: Self.layout) == [.moveGroup(Self.g1, index: 3)])
        // A group member is not a top-level target.
        #expect(SidebarReorder.ops(moveGroup: Self.g1, before: .project(Self.e), in: Self.layout) == [.moveGroup(Self.g1, index: 3)])
    }

    // MARK: sessions

    @Test func aSessionMovesBeforeAnother() {
        let ops = SidebarReorder.ops(moveSession: Self.s3, in: Self.a, before: Self.s1, layout: Self.layout)
        #expect(ops == [.moveSession(Self.a, Self.s3, index: 0)])
        #expect(Self.applied(ops, to: Self.layout).sessionOrder[Self.a] == [Self.s3, Self.s1, Self.s2])
    }

    @Test func aSessionMovesDownCountingWhatRemainsAndToTheEnd() {
        let ops = SidebarReorder.ops(moveSession: Self.s1, in: Self.a, before: Self.s3, layout: Self.layout)
        #expect(ops == [.moveSession(Self.a, Self.s1, index: 1)])
        #expect(Self.applied(ops, to: Self.layout).sessionOrder[Self.a] == [Self.s2, Self.s1, Self.s3])
        let end = SidebarReorder.ops(moveSession: Self.s1, in: Self.a, before: nil, layout: Self.layout)
        #expect(end == [.moveSession(Self.a, Self.s1, index: 2)])
        #expect(Self.applied(end, to: Self.layout).sessionOrder[Self.a] == [Self.s2, Self.s3, Self.s1])
    }

    @Test func aSessionDroppedWhereItIsOrOutsideItsOrderIsNoOp() {
        #expect(SidebarReorder.ops(moveSession: Self.s2, in: Self.a, before: Self.s3, layout: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveSession: Self.s2, in: Self.a, before: Self.s2, layout: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveSession: Self.s3, in: Self.a, before: nil, layout: Self.layout).isEmpty)
        // Not in that project's order (the home, another project's session) or an unknown project.
        #expect(SidebarReorder.ops(moveSession: Self.session("home"), in: Self.a, before: Self.s1, layout: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveSession: Self.s1, in: Self.b, before: nil, layout: Self.layout).isEmpty)
    }
}
