import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Move Up / Move Down (#509): one step among a row's siblings, never across containers, only under a manual sort.
@Suite(.timeLimit(.minutes(1))) struct SidebarMoveTests {
    static let host = HostID(rawValue: "h")
    static let d = ProjectID(host: host, local: "d")
    static let e = ProjectID(host: host, local: "e")
    static let p = ProjectID(host: host, local: "p")
    static let s = ProjectID(host: host, local: "s")
    static let work = GroupID(host: host, local: "work")
    static let play = GroupID(host: host, local: "play")
    static let s1 = SessionID(host: host, local: "s1")
    static let s2 = SessionID(host: host, local: "s2")
    static let s3 = SessionID(host: host, local: "s3")
    static let c1 = SessionID(host: host, local: "c1")
    static let c2 = SessionID(host: host, local: "c2")

    /// d, Work [p, s], Play [], e. s's flat order: s1, s2, c1, c2, s3; c1 and c2 are s1's children.
    static let layout = SidebarLayout(
        entries: [
            .project(d),
            .group(SidebarGroup(id: work, name: "Work", projectIDs: [p, s])),
            .group(SidebarGroup(id: play, name: "Play")),
            .project(e),
        ],
        sessionOrder: [s: [s1, s2, c1, c2, s3]]
    )

    /// Shown: d, Work, p, s, s1 (c1, c2), s2, s3, Play, e.
    static let rows: [SidebarDrop.Slot] = [
        .init(id: .project(d), project: d, group: nil),
        .init(id: .group(work), project: nil, group: work),
        .init(id: .project(p), project: p, group: work),
        .init(id: .project(s), project: s, group: work),
        .init(id: .session(s1), project: s, group: work),
        .init(id: .session(c1), project: s, group: work, parent: s1),
        .init(id: .session(c2), project: s, group: work, parent: s1),
        .init(id: .session(s2), project: s, group: work),
        .init(id: .session(s3), project: s, group: work),
        .init(id: .group(play), project: nil, group: play),
        .init(id: .project(e), project: e, group: nil),
    ]

    private func move(_ id: SidebarRowID, _ direction: SidebarMove.Direction, layout: SidebarLayout = layout) -> [SidebarOp] {
        SidebarMove.ops(moving: id, direction, rows: Self.rows, layout: layout)
    }

    @Test func aTopLevelProjectStepsOverTheEntryNextToIt() {
        #expect(move(.project(Self.d), .down) == [.moveProject(Self.d, group: nil, index: 1)])
        #expect(move(.project(Self.e), .up) == [.moveProject(Self.e, group: nil, index: 2)])
        #expect(move(.project(Self.d), .up) == [], "already first")
        #expect(move(.project(Self.e), .down) == [], "already last")
    }

    @Test func aGroupedProjectStepsAmongItsGroupsMembersOnly() {
        #expect(move(.project(Self.p), .down) == [.moveProject(Self.p, group: Self.work, index: 1)])
        #expect(move(.project(Self.s), .up) == [.moveProject(Self.s, group: Self.work, index: 0)])
        #expect(move(.project(Self.p), .up) == [], "the group's first member stays in the group")
        #expect(move(.project(Self.s), .down) == [], "the group's last member stays in the group")
    }

    @Test func aGroupStepsAmongTheTopLevelEntries() {
        #expect(move(.group(Self.work), .up) == [.moveGroup(Self.work, index: 0)])
        #expect(move(.group(Self.work), .down) == [.moveGroup(Self.work, index: 2)])
        #expect(move(.group(Self.play), .down) == [.moveGroup(Self.play, index: 3)])
    }

    /// #1582: the layout is one list of every space's entries; a step passes the hidden ones over.
    @Test func aTopLevelStepPassesOverTheEntriesOfOtherSpaces() {
        let home = SpaceID(host: Self.host, local: "home"), side = SpaceID(host: Self.host, local: "side")
        var layout = Self.layout
        layout.spaces = [SidebarSpace(id: home, name: "Home"), SidebarSpace(id: side, name: "Side")]
        layout.projectSpaces = [Self.d: home, Self.e: home]
        layout.entries = [
            .project(Self.d), .group(SidebarGroup(id: Self.work, name: "Work", projectIDs: [Self.p, Self.s], space: side)),
            .group(SidebarGroup(id: Self.play, name: "Play", space: side)), .project(Self.e),
        ]
        #expect(move(.project(Self.e), .up, layout: layout) == [.moveProject(Self.e, group: nil, index: 0)])
        #expect(move(.project(Self.d), .down, layout: layout) == [.moveProject(Self.d, group: nil, index: 3)])
        #expect(move(.group(Self.play), .up, layout: layout) == [.moveGroup(Self.play, index: 1)])
        #expect(move(.group(Self.work), .up, layout: layout) == [], "first in its space")
        #expect(move(.group(Self.play), .down, layout: layout) == [], "last in its space")
    }

    @Test func aSessionStepsOverItsTopLevelSiblingWithItsChildrenSkipped() {
        // s2 up: before s1 (s1's children follow s1 in the tree whatever the flat order).
        #expect(move(.session(Self.s2), .up) == [.moveSession(Self.s, Self.s2, index: 0)])
        // s1 down: after s2, before the next item in the flat order.
        #expect(move(.session(Self.s1), .down) == [.moveSession(Self.s, Self.s1, index: 1)])
        // s3 down: last top-level session.
        #expect(move(.session(Self.s3), .down) == [])
        #expect(move(.session(Self.s1), .up) == [])
    }

    @Test func aChildStepsAmongItsSiblingsUnderTheSameParent() {
        #expect(move(.session(Self.c2), .up) == [.moveSession(Self.s, Self.c2, index: 2)])
        #expect(move(.session(Self.c1), .down) == [.moveSession(Self.s, Self.c1, index: 3)])
        #expect(move(.session(Self.c1), .up) == [], "never above its parent")
        #expect(move(.session(Self.c2), .down) == [], "never out of its parent's run")
    }

    @Test func aNonManualSortTurnsOffMovesOfItsKind() {
        var alphabetical = Self.layout
        alphabetical.projectSort = .alphabetical
        #expect(move(.project(Self.d), .down, layout: alphabetical) == [])
        #expect(move(.group(Self.work), .down, layout: alphabetical) == [])
        #expect(move(.session(Self.s1), .down, layout: alphabetical) != [], "sessions follow their own sort")
        var recent = Self.layout
        recent.sessionSort = .recentActivity
        #expect(move(.session(Self.s1), .down, layout: recent) == [])
        #expect(move(.project(Self.d), .down, layout: recent) != [])
    }

    @Test func anUnknownRowMovesNothing() {
        let gone = ProjectID(host: Self.host, local: "gone")
        #expect(move(.project(gone), .down) == [])
        #expect(move(.session(SessionID(host: Self.host, local: "gone")), .up) == [])
    }
}
