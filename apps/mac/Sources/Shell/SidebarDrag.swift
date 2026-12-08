import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorUI

/// One List row of the sidebar `ForEach`: a `SidebarRow`, or a run of group headers right under one another (collapsed,
/// or expanded with no members) sharing ONE List row so they sit `Spacing.xs` apart: a macOS 27 sidebar List pads every
/// row to its row-size floor (32pt at the default size; `defaultMinListRowHeight` and per-row `sidebarRowSize` are
/// ignored, hosted-measured), which put ~13pt between stacked 22pt headers. Each header in a run stays its own drag
/// source, frame and accessibility element (keyed by its `SidebarRowID`), so drops and the drag logic see the same
/// rows either way.
enum SidebarListRow: Identifiable, Equatable {
    case row(SidebarRow)
    /// Two or more consecutive group headers, in order.
    case groupRun([SidebarModel.GroupHeader])

    /// A run is keyed by its first header: collapsing the next group extends the same List row.
    var id: SidebarRowID {
        switch self {
        case .row(let row): row.id
        case .groupRun(let headers): .group(headers[0].id)
        }
    }

    /// The headers a row draws: a lone header is a run of one, so a run growing or shrinking to one never swaps the
    /// view the List row holds (that swap slid the first group's header while its neighbour collapsed).
    var headers: [SidebarModel.GroupHeader]? {
        switch self {
        case .row(.group(let header)): [header]
        case .row: nil
        case .groupRun(let headers): headers
        }
    }

    /// The `SidebarRow`s this List row draws.
    func rows(in rows: [SidebarRow]) -> [SidebarRow] {
        switch self {
        case .row(let row): [row]
        case .groupRun(let headers): headers.map(SidebarRow.group)
        }
    }

    /// The loose projects drawn right after a group's last row: they get air above (a spacer row), so a project that
    /// left the group doesn't read as its last member.
    static func separatedProjects(_ rows: [SidebarRow]) -> Set<SidebarRowID> {
        var result: Set<SidebarRowID> = []
        for (previous, row) in zip(rows, rows.dropFirst()) {
            if case .project(let section) = row, section.group == nil, previous.slot.group != nil { result.insert(row.id) }
        }
        return result
    }

    static func rows(_ rows: [SidebarRow]) -> [SidebarListRow] {
        var result: [SidebarListRow] = []
        var run: [SidebarModel.GroupHeader] = []
        func flush() {
            if run.count == 1 { result.append(.row(.group(run[0]))) } else if run.count > 1 { result.append(.groupRun(run)) }
            run = []
        }
        for row in rows {
            if case .group(let header) = row {
                run.append(header)
            } else {
                flush()
                result.append(.row(row))
            }
        }
        flush()
        return result
    }
}

/// The sidebar drag's unobserved bookkeeping (#304): writing it never re-runs the sidebar body.
///
/// Frames: where the List and its on-screen rows sit in the window (`.global`). A drop's location is in the List's own
/// visible space (VM-verified in a scrolled List: rows' window frames move with the scroll, the location doesn't) and
/// each row is hosted in its own table cell (a named space on the List doesn't reach it: 57pt off, VM-traced), so both
/// go through the window: the List's top plus the location is the pointer's window height.
@MainActor final class SidebarDragTracking {
    var list: CGRect = .zero
    /// Every row's last reported frame (kept while it is off screen: a placement's disappearance may come after the
    /// next placement's report, and no report follows it).
    private var reported: [SidebarRowID: CGRect] = [:]
    /// How many placements of each row are on screen: a List may show a row in a new cell before the old one
    /// disappears, or after.
    private var shown: [SidebarRowID: Int] = [:]
    /// The row whose payload SwiftUI last asked for. SwiftUI may ask before the drag session starts (VM-traced: three
    /// times before `.initial`), so it becomes the drag in flight only once the session reports it.
    var source: SidebarRowID?

    /// The frames of the rows on screen.
    var frames: [SidebarRowID: CGRect] { reported.filter { (shown[$0.key] ?? 0) > 0 } }

    func setFrame(_ frame: CGRect, of id: SidebarRowID) { reported[id] = frame }
    func appeared(_ id: SidebarRowID) { shown[id, default: 0] += 1 }
    func disappeared(_ id: SidebarRowID) { shown[id] = max((shown[id] ?? 0) - 1, 0) }

    /// The row under `location` (the List's space); see `SidebarDrop.hit`.
    func hit(_ location: CGPoint, rows slots: [SidebarDrop.Slot]) -> SidebarDrop.Hit? {
        SidebarDrop.hit(list.minY + location.y, frames: frames, rows: slots)
    }
}
