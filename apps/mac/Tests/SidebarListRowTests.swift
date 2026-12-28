import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// The Mac sidebar's own drag pieces (#304): the frame bookkeeping, the group ring against the header outline, the List
/// rows (spacers, header runs). The shared drop rules are PercolatorUI's `SidebarDropTests`.
@Suite(.timeLimit(.minutes(1))) struct SidebarListRowTests {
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

    /// #1652: SwiftUI asks for a row's drag preview as it builds the row; the bitmap is drawn for a drag only.
    @MainActor @Test func aRowComingIntoViewDrawsNoDragPreview() async throws {
        var drawn = 0, shown = 0
        let tracking = SidebarDragTracking()
        let window = TestWindow(size: NSSize(width: 260, height: 300))
        window.contentView = NSHostingView(rootView: List(0..<5, id: \.self) { index in
            Text("row \(index)")
                .modifier(SidebarDragSource(id: .session(Self.d1), disabledHelp: nil, tracking: tracking) {
                    drawn += 1
                    return AnyView(Text("preview"))
                })
                .onAppear { shown += 1 }
        })
        window.show()
        defer { window.close() }
        while shown < 5 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(drawn == 0)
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

    @Test func aLooseProjectAfterAGroupGetsASpacerButOneAfterALooseProjectDoesNot() {
        let projects = [
            Project(id: Self.d, name: "dotfiles", path: "/d", isGitRepository: true),
            Project(id: Self.p, name: "percolator", path: "/p", isGitRepository: true),
            Project(id: Self.s, name: "snout", path: "/s", isGitRepository: true),
            Project(id: Self.x, name: "x", path: "/x", isGitRepository: true),
        ]
        let layout = SidebarLayout(
            entries: [.project(Self.x), .group(SidebarGroup(id: Self.work, name: "Work", projectIDs: [Self.p])), .project(Self.d), .project(Self.s)],
            sessionOrder: [:]
        )
        let rows = SidebarRow.rows(of: SidebarModel(projects: projects, sessions: [], layout: layout))
        #expect(SidebarListRow.separatedProjects(rows) == [.project(Self.d)])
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
        // A lone header and a run both draw through `headers`, so a run growing to or shrinking from one keeps its view.
        #expect(expanded.compactMap(\.headers).map { $0.map(\.id) } == [[Self.work], [Self.play, third]])
        #expect(expanded.contains { $0.id == .project(Self.p) && $0.headers == nil })
        // Every row is shown exactly once, in order.
        let flattened = expanded.flatMap { row -> [SidebarRowID] in
            switch row {
            case .row(let row): [row.id]
            case .groupRun(let headers): headers.map { .group($0.id) }
            }
        }
        #expect(flattened == SidebarRow.rows(of: SidebarModel(projects: projects, sessions: [], layout: layout, collapsedGroups: [Self.play])).map(\.id))
    }
}
