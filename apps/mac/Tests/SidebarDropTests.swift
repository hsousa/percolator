import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import Percolator_Dev

/// Sidebar drag-and-drop decisions (#304): what a drop before a row means, the ops it sends, the insertion line, and the
/// sort modes that turn dragging off.
@Suite(.timeLimit(.minutes(1))) struct SidebarDropTests {
    static let host = HostID(rawValue: "h")
    static let d = ProjectID(host: host, local: "d")
    static let p = ProjectID(host: host, local: "p")
    static let s = ProjectID(host: host, local: "s")
    static let x = ProjectID(host: host, local: "x")
    static let work = GroupID(host: host, local: "work")
    static let play = GroupID(host: host, local: "play")
    static let d1 = SessionID(host: host, local: "d1")
    static let p1 = SessionID(host: host, local: "p1")
    static let s1 = SessionID(host: host, local: "s1")
    static let s2 = SessionID(host: host, local: "s2")

    /// dotfiles (loose), Work [percolator, snout], Play [x] (collapsed: header only on screen).
    static let layout = SidebarLayout(
        entries: [
            .project(d),
            .group(SidebarGroup(id: work, name: "Work", projectIDs: [p, s])),
            .group(SidebarGroup(id: play, name: "Play", projectIDs: [x])),
        ],
        sessionOrder: [d: [d1], p: [p1], s: [s1, s2]]
    )

    static let rows: [SidebarDrop.Slot] = [
        .init(id: .project(d), project: d, group: nil),
        .init(id: .session(d1), project: d, group: nil),
        .init(id: .group(work), project: nil, group: work),
        .init(id: .project(p), project: p, group: work),
        .init(id: .session(p1), project: p, group: work),
        .init(id: .project(s), project: s, group: work),
        .init(id: .session(s1), project: s, group: work),
        .init(id: .session(s2), project: s, group: work),
        .init(id: .group(play), project: nil, group: play),
    ]

    private func ops(_ dragged: SidebarRowID, before: SidebarRowID?, layout: SidebarLayout = layout) -> [SidebarOp] {
        SidebarDrop.ops(dragging: dragged, before: before, rows: Self.rows, layout: layout)
    }

    private func groupEntry(_ id: GroupID) -> SidebarEntry { .group(SidebarGroup(id: id, name: "")) }

    // MARK: Hit test (the List-level drop)

    @Test func aHeightHitsTheFirstFramedRowWhoseBottomIsBelowIt() {
        // Rows off screen have no frame: only these three are framed.
        let frames: [SidebarRowID: CGRect] = [
            .project(Self.d): CGRect(x: 0, y: 100, width: 200, height: 30),
            .session(Self.d1): CGRect(x: 0, y: 140, width: 200, height: 20),
            .group(Self.work): CGRect(x: 0, y: 170, width: 200, height: 22),
        ]
        let hit = { (y: CGFloat) in SidebarDrop.hit(y, frames: frames, rows: Self.rows) }
        #expect(hit(115) == .init(row: .project(Self.d), fraction: 0.5))
        #expect(hit(90) == .init(row: .project(Self.d), fraction: 0), "above the first row: its top edge")
        #expect(hit(135) == .init(row: .session(Self.d1), fraction: 0), "the gap above a row: its top edge")
        #expect(hit(400) == .init(row: .group(Self.work), fraction: 1), "past the last framed row: its bottom")
        #expect(SidebarDrop.hit(100, frames: [:], rows: Self.rows) == nil)
    }

    @Test func aDragReleasedOverItsOwnRowIsAClickExceptOnAGroupHeader() {
        let own = SidebarDrop.Hit(row: .session(Self.s1), fraction: 0.9)
        #expect(SidebarDrop.slippedClick(dragging: .session(Self.s1), releasedOver: own) == .session(Self.s1))
        let header = SidebarDrop.Hit(row: .project(Self.p), fraction: 0.1)
        #expect(SidebarDrop.slippedClick(dragging: .project(Self.p), releasedOver: header) == .project(Self.p))
        let next = SidebarDrop.Hit(row: .session(Self.s2), fraction: 0.1)
        #expect(SidebarDrop.slippedClick(dragging: .session(Self.s1), releasedOver: next) == nil, "another row: a real drop")
        let group = SidebarDrop.Hit(row: .group(Self.work), fraction: 0.5)
        #expect(SidebarDrop.slippedClick(dragging: .group(Self.work), releasedOver: group) == nil, "never collapses")
    }

    // MARK: Hover (where a hit lands)

    /// A List row moving to a new cell (same view identity, same state) can report its frame there and appear before or
    /// after the old placement disappears; in every order the row ends visible with its latest frame.
    @MainActor @Test func aRowStaysHittableWhateverOrderItsPlacementsAppearAndDisappearIn() {
        let row = SidebarRowID.project(Self.d)
        let slots: [SidebarDrop.Slot] = [.init(id: row, project: Self.d, group: nil)]
        let old = CGRect(x: 0, y: 10, width: 100, height: 30), new = CGRect(x: 0, y: 12, width: 100, height: 30)
        typealias Step = (SidebarDragTracking) -> Void
        let orders: [[Step]] = [
            // New appears and reports, then the old placement disappears.
            [{ $0.appeared(row) }, { $0.setFrame(new, of: row) }, { $0.disappeared(row) }],
            // The old placement disappears first.
            [{ $0.disappeared(row) }, { $0.appeared(row) }, { $0.setFrame(new, of: row) }],
            // The new frame comes before the old disappearance, the new appearance after it.
            [{ $0.setFrame(new, of: row) }, { $0.disappeared(row) }, { $0.appeared(row) }],
        ]
        for steps in orders {
            let tracking = SidebarDragTracking()
            tracking.appeared(row)
            tracking.setFrame(old, of: row)
            for step in steps { step(tracking) }
            #expect(tracking.frames == [row: new])
        }
        // Gone for good: no frame to hit.
        let tracking = SidebarDragTracking()
        tracking.appeared(row)
        tracking.setFrame(old, of: row)
        tracking.disappeared(row)
        #expect(tracking.frames.isEmpty)
        #expect(tracking.hit(CGPoint(x: 5, y: 15), rows: slots) == nil)
        // The List's top plus the drop's List-local location is the window height the frames are read in.
        tracking.appeared(row)
        tracking.list = CGRect(x: 0, y: 50, width: 200, height: 400)
        tracking.setFrame(CGRect(x: 0, y: 60, width: 100, height: 20), of: row)
        #expect(tracking.hit(CGPoint(x: 5, y: 15), rows: slots) == SidebarDrop.Hit(row: row, fraction: 0.25))
    }

    @Test func aRowsUpperHalfIsTheSlotBeforeItAndItsLowerHalfTheSlotAfterIt() {
        let hover = { (row: SidebarRowID, fraction: Double) in
            SidebarDrop.hover(dragging: .session(Self.s2), over: row, fraction: fraction, rows: Self.rows)
        }
        #expect(hover(.session(Self.s1), 0.2) == .before(.session(Self.s1)))
        #expect(hover(.session(Self.s1), 0.8) == .before(.session(Self.s2)))
        #expect(hover(.group(Self.play), 0.9) == .before(nil), "past the last row: the end")
        #expect(hover(.session(Self.d1), 0.5) == .before(.group(Self.work)))
        #expect(SidebarDrop.hover(dragging: .session(Self.s2), over: .session(SessionID(host: Self.host, local: "gone")), fraction: 0.5, rows: Self.rows) == nil)
    }

    @Test func aProjectOverAGroupHeadersLowerPartJoinsItAndOverItsTopEdgeLandsBeforeIt() {
        #expect(SidebarDrop.hover(dragging: .project(Self.d), over: .group(Self.play), fraction: 0.5, rows: Self.rows) == .intoGroup(Self.play))
        #expect(SidebarDrop.hover(dragging: .project(Self.d), over: .group(Self.play), fraction: 0.1, rows: Self.rows) == .before(.group(Self.play)))
        #expect(SidebarDrop.ops(dragging: .project(Self.d), at: .intoGroup(Self.play), rows: Self.rows, layout: Self.layout)
            == SidebarDrop.ops(dragging: .project(Self.d), intoGroup: Self.play, layout: Self.layout))
        #expect(SidebarDrop.indicator(dragging: .project(Self.d), at: .intoGroup(Self.play), rows: Self.rows, layout: Self.layout) == nil)
        // A group over a group header: halves, never into.
        #expect(SidebarDrop.hover(dragging: .group(Self.work), over: .group(Self.play), fraction: 0.6, rows: Self.rows) == .before(nil))
    }

    @Test func aHoverSlotDrawsTheSameLineAsItsTarget() {
        let line = SidebarDrop.indicator(dragging: .project(Self.d), at: .before(.group(Self.play)), rows: Self.rows, layout: Self.layout)
        #expect(line == SidebarDrop.Indicator(row: .group(Self.play), edge: .top, fullWidth: true))
    }

    // MARK: Projects

    @Test func aProjectDroppedBeforeAGroupHeaderGoesToTheTopLevel() {
        #expect(SidebarDrop.target(dragging: .project(Self.d), before: .group(Self.play), rows: Self.rows, layout: Self.layout)
            == .topLevel(before: groupEntry(Self.play)))
        #expect(ops(.project(Self.d), before: .group(Self.play)) == [.moveProject(Self.d, group: nil, index: 1)])
    }

    @Test func aProjectDroppedAmongAGroupsMembersJoinsTheGroup() {
        #expect(ops(.project(Self.d), before: .project(Self.s)) == [.moveProject(Self.d, group: Self.work, index: 1)])
    }

    @Test func aGroupedProjectDraggedAboveItsHeaderLeavesTheGroup() {
        #expect(ops(.project(Self.s), before: .group(Self.work)) == [.moveProject(Self.s, group: nil, index: 1)])
    }

    @Test func aProjectDroppedAmongAnotherProjectsSessionsLandsRightAfterThatProject() {
        // Among snout's sessions (last in Work): Work's end.
        #expect(SidebarDrop.target(dragging: .project(Self.p), before: .session(Self.s1), rows: Self.rows, layout: Self.layout)
            == .group(Self.work, before: nil))
        #expect(ops(.project(Self.p), before: .session(Self.s1)) == [.moveProject(Self.p, group: Self.work, index: 1)])
        // Among percolator's: before snout, in Work.
        #expect(ops(.project(Self.d), before: .session(Self.p1)) == [.moveProject(Self.d, group: Self.work, index: 1)])
        // Among dotfiles' own sessions: right after itself, i.e. where it is.
        #expect(ops(.project(Self.d), before: .session(Self.d1)) == [])
    }

    @Test func aProjectDroppedAtTheEndGoesLastAtTheTopLevel() {
        #expect(ops(.project(Self.d), before: nil) == [.moveProject(Self.d, group: nil, index: 2)])
        #expect(ops(.project(Self.p), before: nil) == [.moveProject(Self.p, group: nil, index: 3)])
    }

    @Test func aProjectDroppedOnAGroupHeaderIsAppendedToIt() {
        #expect(SidebarDrop.ops(dragging: .project(Self.d), intoGroup: Self.play, layout: Self.layout)
            == [.moveProject(Self.d, group: Self.play, index: 1)])
        // Already its last member: nothing.
        #expect(SidebarDrop.ops(dragging: .project(Self.s), intoGroup: Self.work, layout: Self.layout) == [])
        // Only projects combine into a group.
        #expect(SidebarDrop.ops(dragging: .group(Self.work), intoGroup: Self.play, layout: Self.layout) == [])
        #expect(SidebarDrop.ops(dragging: .session(Self.s1), intoGroup: Self.play, layout: Self.layout) == [])
    }

    @Test func aDropOnItselfOrAnUnknownRowDoesNothing() {
        #expect(ops(.project(Self.d), before: .project(Self.d)) == [])
        #expect(ops(.project(Self.d), before: .project(ProjectID(host: Self.host, local: "gone"))) == [])
    }

    // MARK: Groups

    @Test func aGroupMovesAmongTopLevelEntriesOnly() {
        #expect(ops(.group(Self.work), before: .project(Self.d)) == [.moveGroup(Self.work, index: 0)])
        // Right under Work's header (its first member): before Work.
        #expect(ops(.group(Self.play), before: .project(Self.p)) == [.moveGroup(Self.play, index: 1)])
        // Further down inside Work: after Work, which is where Play already is.
        #expect(ops(.group(Self.play), before: .project(Self.s)) == [])
        #expect(ops(.group(Self.work), before: nil) == [.moveGroup(Self.work, index: 2)])
    }

    @Test func aGroupDroppedAmongItsOwnMembersStaysPut() {
        #expect(SidebarDrop.target(dragging: .group(Self.work), before: .project(Self.s), rows: Self.rows, layout: Self.layout) == nil)
        #expect(ops(.group(Self.work), before: .session(Self.p1)) == [])
    }

    // MARK: Sessions

    @Test func aSessionReordersWithinItsProject() {
        #expect(ops(.session(Self.s2), before: .session(Self.s1)) == [.moveSession(Self.s, Self.s2, index: 0)])
        // Past the project's last session (before the next header): its end.
        #expect(ops(.session(Self.s1), before: .group(Self.play)) == [.moveSession(Self.s, Self.s1, index: 1)])
    }

    @Test func aSessionDroppedOutsideItsProjectIsIgnored() {
        #expect(SidebarDrop.target(dragging: .session(Self.p1), before: .session(Self.s1), rows: Self.rows, layout: Self.layout) == nil)
        #expect(ops(.session(Self.s1), before: .project(Self.p)) == [])
        #expect(ops(.session(Self.d1), before: nil) == [])
    }

    // MARK: Sort modes

    @Test func aNonManualSortTurnsOffDraggingOfItsKind() {
        var alphabetical = Self.layout
        alphabetical.projectSort = .alphabetical
        #expect(!SidebarDrop.canDrag(.project, in: alphabetical))
        #expect(!SidebarDrop.canDrag(.group, in: alphabetical))
        #expect(SidebarDrop.canDrag(.session, in: alphabetical))
        #expect(SidebarDrop.disabledHelp(.project, in: alphabetical) != nil)
        // A group header says why too, naming groups.
        #expect(SidebarDrop.disabledHelp(.group, in: alphabetical)?.contains("groups") == true)
        #expect(SidebarDrop.disabledHelp(.group, in: Self.layout) == nil)
        #expect(ops(.project(Self.d), before: .group(Self.play), layout: alphabetical) == [])
        #expect(SidebarDrop.ops(dragging: .project(Self.d), intoGroup: Self.play, layout: alphabetical) == [])

        var recent = Self.layout
        recent.sessionSort = .recentActivity
        #expect(!SidebarDrop.canDrag(.session, in: recent))
        #expect(SidebarDrop.canDrag(.project, in: recent))
        #expect(SidebarDrop.disabledHelp(.session, in: recent) != nil)
        #expect(SidebarDrop.disabledHelp(.project, in: recent) == nil)
        #expect(ops(.session(Self.s2), before: .session(Self.s1), layout: recent) == [])
    }

    // MARK: Insertion line

    @Test func theLineIsFullWidthAtTheTopLevelAndInsetInsideAGroupOrProject() {
        #expect(SidebarDrop.indicator(for: .topLevel(before: groupEntry(Self.work)), rows: Self.rows)
            == .init(row: .group(Self.work), edge: .top, fullWidth: true))
        #expect(SidebarDrop.indicator(for: .topLevel(before: nil), rows: Self.rows)
            == .init(row: .group(Self.play), edge: .bottom, fullWidth: true))
        #expect(SidebarDrop.indicator(for: .group(Self.work, before: Self.s), rows: Self.rows)
            == .init(row: .project(Self.s), edge: .top, fullWidth: false))
        #expect(SidebarDrop.indicator(for: .group(Self.work, before: nil), rows: Self.rows)
            == .init(row: .session(Self.s2), edge: .bottom, fullWidth: false))
        #expect(SidebarDrop.indicator(for: .session(Self.s, before: Self.s2), rows: Self.rows)
            == .init(row: .session(Self.s2), edge: .top, fullWidth: false))
        #expect(SidebarDrop.indicator(for: .session(Self.p, before: nil), rows: Self.rows)
            == .init(row: .session(Self.p1), edge: .bottom, fullWidth: false))
        #expect(SidebarDrop.indicator(for: .topLevel(before: nil), rows: []) == nil)
    }

    // MARK: Highlighted group

    private func highlighted(_ dragged: SidebarRowID, _ hover: SidebarDrop.Hover?, layout: SidebarLayout = layout) -> GroupID? {
        SidebarDrop.highlightedGroup(dragging: dragged, at: hover, rows: Self.rows, layout: layout)
    }

    @Test func aMemberDraggedWithinItsGroupKeepsItHighlighted() {
        // Over itself (no move), among its group's members or sessions: Work.
        #expect(highlighted(.project(Self.p), .before(.project(Self.p))) == Self.work)
        #expect(highlighted(.project(Self.p), .before(.session(Self.s1))) == Self.work)
        #expect(highlighted(.project(Self.s), .before(.project(Self.p))) == Self.work)
        // Its own sessions' slot = right after itself, in Work.
        #expect(highlighted(.project(Self.p), .before(.session(Self.p1))) == Self.work)
    }

    @Test func aTopLevelSlotClearsTheHighlightAndAnotherGroupTakesIt() {
        // Above its header or past the group: top level, nothing outlined.
        #expect(highlighted(.project(Self.p), .before(.group(Self.work))) == nil)
        #expect(highlighted(.project(Self.p), .before(.group(Self.play))) == nil)
        #expect(highlighted(.project(Self.p), .before(nil)) == nil)
        // Onto another group's header: that group.
        #expect(highlighted(.project(Self.p), .intoGroup(Self.play)) == Self.play)
        // A loose project dragged among Work's members: Work; over itself: none (it is in no group).
        #expect(highlighted(.project(Self.d), .before(.project(Self.s))) == Self.work)
        #expect(highlighted(.project(Self.d), .before(.project(Self.d))) == nil)
    }

    @Test func onlyAProjectDragUnderManualSortHighlightsAGroup() {
        #expect(highlighted(.project(Self.p), nil) == nil)
        #expect(highlighted(.group(Self.work), .before(.project(Self.s))) == nil)
        #expect(highlighted(.session(Self.s1), .before(.session(Self.s2))) == nil)
        var sorted = Self.layout
        sorted.projectSort = .alphabetical
        #expect(highlighted(.project(Self.p), .before(.project(Self.p)), layout: sorted) == nil)
    }

    // MARK: Feedback geometry

    /// Rows 30pt tall with a 10pt gap: row i spans 40i ..< 40i + 30; Play (last) has no frame.
    static let frames: [SidebarRowID: CGRect] = Dictionary(uniqueKeysWithValues: rows.dropLast().enumerated().map { index, slot in
        (slot.id, CGRect(x: 0, y: CGFloat(index) * 40, width: 200, height: 30))
    })

    @Test func theLineSitsInTheMiddleOfTheGapBetweenTwoRowsNeverOverOne() {
        let top = SidebarDrop.Indicator(row: .project(Self.s), edge: .top, fullWidth: false)
        // percolator's session p1 is row 4 (160..<190), snout row 5 (200..<230): the gap's middle.
        #expect(SidebarDrop.lineY(for: top, frames: Self.frames, rows: Self.rows) == 195)
        let bottom = SidebarDrop.Indicator(row: .session(Self.p1), edge: .bottom, fullWidth: false)
        #expect(SidebarDrop.lineY(for: bottom, frames: Self.frames, rows: Self.rows) == 195)
        // Nothing framed on the far side: just past the row's edge.
        let first = SidebarDrop.Indicator(row: .project(Self.d), edge: .top, fullWidth: true)
        #expect(SidebarDrop.lineY(for: first, frames: Self.frames, rows: Self.rows) == -SidebarDrop.lineOutset)
        let last = SidebarDrop.Indicator(row: .session(Self.s2), edge: .bottom, fullWidth: false)
        #expect(SidebarDrop.lineY(for: last, frames: Self.frames, rows: Self.rows) == 310 + SidebarDrop.lineOutset)
        // A row with no frame: no line.
        let unframed = SidebarDrop.Indicator(row: .group(Self.play), edge: .top, fullWidth: true)
        #expect(SidebarDrop.lineY(for: unframed, frames: Self.frames, rows: Self.rows) == nil)
    }

    @Test func aGroupsExtentRunsFromItsHeaderToItsLastFramedRow() {
        // Work: header row 2 (80) to snout's s2, row 7 (ends 310).
        #expect(SidebarDrop.groupExtent(Self.work, frames: Self.frames, rows: Self.rows) == CGRect(x: 0, y: 80, width: 200, height: 230))
        #expect(SidebarDrop.groupExtent(Self.play, frames: Self.frames, rows: Self.rows) == nil)
    }

    @Test func theHighlightIsPaddedOutsideItsGroupButStopsShortOfItsNeighbours() throws {
        let pad = SidebarDrop.highlightPadding, clearance = SidebarDrop.highlightClearance
        let list = CGRect(x: -3, y: -100, width: 210, height: 1000)
        // Work (80...310): a 10pt gap above (dotfiles' session ends at 70) gives half less the clearance; nothing framed
        // below, the full padding; sideways the padding, cut at the List's left edge.
        let work = SidebarDrop.highlightBox(Self.work, frames: Self.frames, rows: Self.rows, bounds: list)
        let top = min(pad, 10 / 2 - clearance)
        #expect(work == CGRect(x: -3, y: 80 - top, width: 3 + min(200 + SidebarDrop.highlightPaddingX, 207), height: 230 + top + pad))
        // Play stacked 4pt under Work's last row: its ring keeps a gap to that row (never reaches it).
        var frames = Self.frames
        frames[.group(Self.play)] = CGRect(x: 0, y: 314, width: 200, height: 22)
        let play = try #require(SidebarDrop.highlightBox(Self.play, frames: frames, rows: Self.rows, bounds: list))
        #expect(play.minY == 314 - max(min(pad, 4 / 2 - clearance), 0))
        #expect(play.minY > 310)
        #expect(play.maxY == 336 + pad)
        #expect(SidebarDrop.highlightBox(Self.play, frames: Self.frames, rows: Self.rows, bounds: list) == nil)
    }

    /// Ring outside the header outline outside the glyph, for a hovered header stacked 4pt between two others (the
    /// tightest case), with its content starting at the row's edge (VM-measured: glyph x = row x = 16).
    @MainActor @Test func theGroupRingTheHeaderOutlineAndTheGlyphStaySeparate() throws {
        let above = GroupID(host: Self.host, local: "above"), below = GroupID(host: Self.host, local: "below")
        let slots: [SidebarDrop.Slot] = [above, Self.work, below].map { .init(id: .group($0), project: nil, group: $0) }
        let row = CGRect(x: 16, y: 100, width: 228, height: 22)
        let frames: [SidebarRowID: CGRect] = [
            .group(above): row.offsetBy(dx: 0, dy: -26), .group(Self.work): row, .group(below): row.offsetBy(dx: 0, dy: 26),
        ]
        let glyph = CGRect(x: row.minX, y: row.midY - 8, width: 16, height: 16)
        let outline = SidebarGroupHeader<EmptyView, EmptyModifier>.outlineRect(content: row)
        let ring = try #require(SidebarDrop.highlightBox(Self.work, frames: frames, rows: slots, bounds: CGRect(x: -1, y: 0, width: 262, height: 600)))
        // The outline encloses the glyph and the trailing control (at the content's end) with ≥ 4pt to spare sideways.
        #expect(glyph.minX - outline.minX >= 4)
        #expect(outline.maxX - row.maxX >= 4)
        #expect(outline.minY <= glyph.minY && outline.maxY >= glyph.maxY)
        // The ring encloses the outline with ≥ 3pt on every side, and stays off the stacked neighbours.
        #expect(outline.minX - ring.minX >= 3)
        #expect(ring.maxX - outline.maxX >= 3)
        #expect(outline.minY - ring.minY >= 3)
        #expect(ring.maxY - outline.maxY >= 3)
        #expect(ring.minY > row.minY - 4)
        #expect(ring.maxY < row.maxY + 4)
    }

    @Test func groupHeadersRightUnderOneAnotherShareAListRow() {
        let projects = [
            Project(id: Self.d, name: "dotfiles", path: "/d", isGitRepository: true),
            Project(id: Self.p, name: "percolator", path: "/p", isGitRepository: true),
            Project(id: Self.s, name: "snout", path: "/s", isGitRepository: true),
            Project(id: Self.x, name: "x", path: "/x", isGitRepository: true),
        ]
        let third = GroupID(host: Self.host, local: "third")
        var layout = Self.layout
        layout.entries.append(.group(SidebarGroup(id: third, name: "Third")))
        func listRows(collapsed: Set<GroupID>) -> [SidebarListRow] {
            SidebarListRow.rows(SidebarRow.rows(of: SidebarModel(projects: projects, sessions: [], layout: layout, collapsedGroups: collapsed)))
        }
        func runs(_ rows: [SidebarListRow]) -> [[GroupID]] {
            rows.compactMap { if case .groupRun(let headers) = $0 { headers.map(\.id) } else { nil } }
        }
        // Work collapsed: Work, Play and Third (empty) are one run, keyed by Work; dotfiles stays its own row.
        let collapsed = listRows(collapsed: [Self.work, Self.play])
        #expect(runs(collapsed) == [[Self.work, Self.play, third]])
        #expect(collapsed.map(\.id) == [.project(Self.d), .group(Self.work)])
        // Work expanded: its header stands alone (a member follows); Play and Third (both header-only) share a row.
        let expanded = listRows(collapsed: [Self.play])
        #expect(runs(expanded) == [[Self.play, third]])
        #expect(expanded.map(\.id) == [.project(Self.d), .group(Self.work), .project(Self.p), .project(Self.s), .group(Self.play)])
        // Every row is shown exactly once, in order.
        let flattened = expanded.flatMap { row -> [SidebarRowID] in
            switch row {
            case .row(let row): [row.id]
            case .groupRun(let headers): headers.map { .group($0.id) }
            }
        }
        #expect(flattened == SidebarRow.rows(of: SidebarModel(projects: projects, sessions: [], layout: layout, collapsedGroups: [Self.play])).map(\.id))
    }

    // MARK: Rows

    @Test func rowsFollowTheModelGroupHeadersThenMembersThenSessions() {
        let projects = [
            Project(id: Self.d, name: "dotfiles", path: "/d", isGitRepository: true),
            Project(id: Self.p, name: "percolator", path: "/p", isGitRepository: true),
            Project(id: Self.s, name: "snout", path: "/s", isGitRepository: true),
            Project(id: Self.x, name: "x", path: "/x", isGitRepository: true),
        ]
        func session(_ id: SessionID, _ project: ProjectID) -> Session {
            Session(
                id: id, projectID: project, name: id.local, workspace: .root, status: .idle, agents: [],
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
            )
        }
        let sessions = [session(Self.d1, Self.d), session(Self.p1, Self.p), session(Self.s1, Self.s), session(Self.s2, Self.s)]
        let model = SidebarModel(projects: projects, sessions: sessions, layout: Self.layout, collapsedGroups: [Self.play])
        #expect(SidebarRow.rows(of: model).map(\.slot) == Self.rows)
    }
}

/// New Group / Rename Group names, Move to Group menu, Rename Project (#304).
@Suite(.timeLimit(.minutes(1))) struct SidebarGroupMenuTests {
    static let host = HostID(rawValue: "h")
    static let a = ProjectID(host: host, local: "a")
    static let b = ProjectID(host: host, local: "b")
    static let work = GroupID(host: host, local: "work")
    static let play = GroupID(host: host, local: "play")
    static let layout = SidebarLayout(entries: [
        .project(a),
        .group(SidebarGroup(id: work, name: "Work", projectIDs: [b])),
        .group(SidebarGroup(id: play, name: "Play")),
    ])

    @Test func anEmptyOrBlankNameIsRefusedAndSaysSoOnlyOnceEdited() {
        #expect(GroupNameRules.problem("", existing: []) == .empty)
        #expect(GroupNameRules.problem("   \n", existing: []) == .empty)
        #expect(GroupNameRules.message(for: .empty, edited: false) == nil)
        #expect(GroupNameRules.message(for: .empty, edited: true) != nil)
        #expect(GroupNameRules.problem("Side", existing: []) == nil)
        #expect(GroupNameRules.message(for: nil, edited: true) == nil)
    }

    @Test func aDuplicateNameIgnoringCaseAndSpacesIsRefused() {
        let names = GroupNameRules.names(in: Self.layout)
        #expect(names == ["Work", "Play"])
        #expect(GroupNameRules.problem(" work ", existing: names) == .duplicate)
        #expect(GroupNameRules.message(for: .duplicate, edited: false) != nil)
        // A rename may keep its own name (another case too).
        let others = GroupNameRules.names(in: Self.layout, excluding: Self.work)
        #expect(GroupNameRules.problem("WORK", existing: others) == nil)
        #expect(GroupNameRules.problem("play", existing: others) == .duplicate)
    }

    @Test func aNewGroupWithAProjectTakesThatProjectsPlace() {
        #expect(GroupNameRules.insertionIndex(for: Self.a, in: Self.layout) == 0)
        #expect(GroupNameRules.insertionIndex(for: Self.b, in: Self.layout) == 1)
        #expect(GroupNameRules.insertionIndex(for: nil, in: Self.layout) == nil)
    }

    @Test func moveToGroupListsEveryGroupCheckingTheCurrentOne() {
        let grouped = MoveToGroupMenu(project: Self.b, layout: Self.layout)
        #expect(grouped.items.map(\.name) == ["Work", "Play"])
        #expect(grouped.items.map(\.isCurrent) == [true, false])
        #expect(grouped.offersRemove)
        let loose = MoveToGroupMenu(project: Self.a, layout: Self.layout)
        #expect(loose.items.allSatisfy { !$0.isCurrent })
        #expect(!loose.offersRemove)
        #expect(MoveToGroupMenu(project: Self.a, layout: .empty).items.isEmpty)
    }

    @Test func moveToGroupAppendsAndRemoveFromGroupPlacesAfterTheGroup() {
        #expect(MoveToGroupMenu.ops(moving: Self.a, to: Self.play, in: Self.layout) == [.moveProject(Self.a, group: Self.play, index: 0)])
        // Its current group: nothing.
        #expect(MoveToGroupMenu.ops(moving: Self.b, to: Self.work, in: Self.layout) == [])
        #expect(MoveToGroupMenu.opsRemoving(Self.b, in: Self.layout) == [.moveProject(Self.b, group: nil, index: 2)])
        #expect(MoveToGroupMenu.opsRemoving(Self.a, in: Self.layout) == [])
    }

    @Test func choosingTheCurrentGroupOfAProjectWithASiblingSendsNothing() {
        // Work [a, b]: the checked Work item for a (a Toggle's set(false)) must not move a after b.
        let layout = SidebarLayout(entries: [
            .group(SidebarGroup(id: Self.work, name: "Work", projectIDs: [Self.a, Self.b])),
            .group(SidebarGroup(id: Self.play, name: "Play")),
        ])
        #expect(MoveToGroupMenu.ops(moving: Self.a, to: Self.work, in: layout) == [])
        #expect(MoveToGroupMenu.ops(moving: Self.b, to: Self.work, in: layout) == [])
        #expect(MoveToGroupMenu.ops(moving: Self.a, to: Self.play, in: layout) == [.moveProject(Self.a, group: Self.play, index: 0)])
    }

    /// Under Alphabetical the mirror is sorted but ops index the manual order. Group entries (and member counts) keep their
    /// manual slots, so Move to Group, Remove from Group and New Group for a grouped project give the manual indices.
    @Test func groupOpsUnderAlphabeticalSortUseIndicesTheManualOrderShares() {
        let c = ProjectID(host: Self.host, local: "c")
        let d = ProjectID(host: Self.host, local: "d")
        let projects = [("zed", Self.a), ("bob", Self.b), ("amy", c), ("cat", d)].map { name, id in
            Project(id: id, name: name, path: "/r/\(name)", isGitRepository: true, homeSessionID: nil)
        }
        // Manual: zed, Work [bob, cat], amy. Alphabetical shows: amy, Work [bob, cat], zed.
        let manual = SidebarLayout(entries: [
            .project(Self.a),
            .group(SidebarGroup(id: Self.work, name: "Work", projectIDs: [Self.b, d])),
            .project(c),
        ], projectSort: .alphabetical)
        let shown = manual.effective(projects: projects, sessions: [])
        #expect(shown.entries.first == .project(c), "the mirror is sorted")

        // Remove from Group: right after the group, index 2 in both.
        let removing = MoveToGroupMenu.opsRemoving(Self.b, in: shown)
        #expect(removing == [.moveProject(Self.b, group: nil, index: 2)])
        // Move to Group: the group's end, the same count in both.
        #expect(MoveToGroupMenu.ops(moving: c, to: Self.work, in: shown) == [.moveProject(c, group: Self.work, index: 2)])
        // New Group from a grouped project: its group's slot, the same in both.
        #expect(GroupNameRules.insertionIndex(for: d, in: shown) == 1)
        // A loose project: the slot it shows in (its manual slot is unknown to the client).
        #expect(GroupNameRules.insertionIndex(for: c, in: shown) == 0)
    }

    @Test func aGroupNameSheetGoesStaleOnceItsGroupOrProjectIsGone() {
        let rename = GroupNameRequest(mode: .rename(Self.work, current: "Work"))
        #expect(!rename.isStale(groups: [Self.work, Self.play], projects: []))
        #expect(rename.isStale(groups: [Self.play], projects: [Self.a]))
        let withProject = GroupNameRequest(mode: .create(project: Self.a))
        #expect(!withProject.isStale(groups: [], projects: [Self.a]))
        #expect(withProject.isStale(groups: [Self.work], projects: [Self.b]))
        #expect(!GroupNameRequest(mode: .create(project: nil)).isStale(groups: [], projects: []))
    }

    @Test func renameProjectNeedsANewNonEmptyName() {
        #expect(!RenameProjectSheet.canSave("", current: "demo"))
        #expect(!RenameProjectSheet.canSave("  ", current: "demo"))
        #expect(!RenameProjectSheet.canSave(" demo ", current: "demo"))
        #expect(RenameProjectSheet.canSave("Demo App", current: "demo"))
    }
}

/// #892: the pinned home row is no drop slot, but the feedback draws around it.
@Suite(.timeLimit(.minutes(1))) struct SidebarDropPinnedTests {
    static let host = HostID(rawValue: "h")
    static let p = ProjectID(host: host, local: "p")
    static let q = ProjectID(host: host, local: "q")
    static let home = SessionID(host: host, local: "home")
    static let s1 = SessionID(host: host, local: "s1")
    static let rows: [SidebarDrop.Slot] = [
        .init(id: .project(p), project: p, group: nil), .init(id: .session(home), project: p, group: nil),
        .init(id: .project(q), project: q, group: nil), .init(id: .session(s1), project: q, group: nil),
    ]

    @Test func aLineUnderAHeaderMovesBelowItsPinnedHome() {
        let header = SidebarDrop.Indicator(row: .project(Self.p), edge: .bottom, fullWidth: true)
        let shown = SidebarDrop.shown(header, rows: Self.rows, pinned: [.session(Self.home)])
        #expect(shown == SidebarDrop.Indicator(row: .session(Self.home), edge: .bottom, fullWidth: true))
    }

    @Test func otherLinesStayWhereTheyAre() {
        let pinned: Set<SidebarRowID> = [.session(Self.home)]
        let top = SidebarDrop.Indicator(row: .project(Self.q), edge: .top, fullWidth: true)
        #expect(SidebarDrop.shown(top, rows: Self.rows, pinned: pinned) == top)
        // A header with no pinned row under it.
        let plain = SidebarDrop.Indicator(row: .project(Self.q), edge: .bottom, fullWidth: true)
        #expect(SidebarDrop.shown(plain, rows: Self.rows, pinned: pinned) == plain)
        // Nothing pinned: unchanged.
        let header = SidebarDrop.Indicator(row: .project(Self.p), edge: .bottom, fullWidth: true)
        #expect(SidebarDrop.shown(header, rows: Self.rows, pinned: []) == header)
    }
}
