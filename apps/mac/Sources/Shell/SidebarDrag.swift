import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorUI
import SwiftUI

/// One row of the sidebar's table (`SidebarTable`): a `SidebarRow`, or a run of group headers right under one another
/// (collapsed, or expanded with no members) sharing ONE table row so they sit `Spacing.xs` apart while a lone header
/// keeps the row floor (`SidebarTable.groupRowFloor`). Each header in a run stays its own drag source, frame and
/// accessibility element (keyed by its `SidebarRowID`), so drops and the drag logic see the same rows either way.
enum SidebarListRow: Identifiable, Equatable {
    case row(SidebarRow)
    /// Two or more consecutive group headers, in order.
    case groupRun([SidebarModel.GroupHeader])

    /// A run is keyed by its first header: collapsing the next group extends the same table row.
    var id: SidebarRowID {
        switch self {
        case .row(let row): row.id
        case .groupRun(let headers): .group(headers[0].id)
        }
    }

    /// The headers a row draws: a lone header is a run of one, so a run growing or shrinking to one never swaps the
    /// view the table row holds (that swap slid the first group's header while its neighbour collapsed).
    var headers: [SidebarModel.GroupHeader]? {
        switch self {
        case .row(.group(let header)): [header]
        case .row: nil
        case .groupRun(let headers): headers
        }
    }

    /// The `SidebarRow`s this table row draws.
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
/// Frames: where the table and its on-screen rows sit in the window (`.global`). A drop's location is in the table's own
/// visible space (rows' window frames move with the scroll, the location doesn't), so both go through the window: the
/// table's top plus the location is the pointer's window height.
@MainActor final class SidebarDragTracking {
    var list: CGRect = .zero
    /// The row being dragged: set by the table when its drag begins, by a group header when SwiftUI asks for its payload
    /// (maybe before the drag session starts, VM-traced: it becomes the drag in flight only once the session reports it).
    var source: SidebarRowID?

    /// The shown space's table answers for its rows (#1715, `SidebarTable`): read when asked, so a scroll costs nothing.
    var liveFrames: (() -> [SidebarRowID: CGRect])?

    /// The frames of the rows on screen.
    var frames: [SidebarRowID: CGRect] { liveFrames?() ?? [:] }

    /// The row under `location` (the table's space); see `SidebarDrop.hit`.
    func hit(_ location: CGPoint, rows slots: [SidebarDrop.Slot]) -> SidebarDrop.Hit? {
        SidebarDrop.hit(list.minY + location.y, frames: frames, rows: slots)
    }
}

/// Why a row the table drags can't be dragged now, as its tooltip; nothing while it can.
struct SidebarDragDisabledHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

/// A group header's drag source (#304; session and project rows are dragged by the table): a plain `.draggable` whose
/// payload SwiftUI asks for when a drag begins (noted in `tracking.source`); while groups can't move
/// (`SidebarDrop.disabledHelp` non-nil) no `.draggable`, only that help line.
///
/// The two branches swap the header's identity when a sort mode changes (hover state restarts; sheets and popovers live
/// outside it). Kept: the plain `.draggable` has no `isEnabled:` form in the macOS 27 SDK.
struct SidebarDragSource: ViewModifier {
    let id: SidebarRowID
    /// Why this row can't be dragged now; nil = draggable.
    let disabledHelp: String?
    let tracking: SidebarDragTracking

    func body(content: Content) -> some View {
        if let disabledHelp {
            content.help(disabledHelp)
        } else {
            content.draggable(payload())
        }
    }

    private func payload() -> SidebarDragPayload {
        tracking.source = id
        return SidebarDragPayload(id: id)
    }
}
