import CoreGraphics
import CoreTransferable
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import UniformTypeIdentifiers

extension UTType {
    /// A dragged sidebar item (#304); exported by the app (`Info.plist` `UTExportedTypeDeclarations`), conforms to `public.data`.
    static let percolatorSidebarItem = UTType(exportedAs: "com.butitworks.percolator.sidebar-item", conformingTo: .data)
}

/// One sidebar list row's identity: a group header, a project header or a session row. The list, the drop's
/// row frames and the drag payload key on it.
enum SidebarRowID: Codable, Hashable, Sendable {
    case group(GroupID)
    case project(ProjectID)
    case session(SessionID)
}

/// What a dragged sidebar row carries (#304). Only this app reads it.
struct SidebarDragPayload: Codable, Hashable, Identifiable, Sendable, Transferable {
    enum Kind: String, Codable, Sendable { case project, group, session }

    let id: SidebarRowID

    var kind: Kind {
        switch id {
        case .group: .group
        case .project: .project
        case .session: .session
        }
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .percolatorSidebarItem)
    }
}

/// The sidebar's flat row list (group headers, project headers, session rows) in display order: what the sidebar
/// `ForEach` shows. Built from `SidebarModel.items`.
enum SidebarRow: Identifiable, Equatable {
    case group(SidebarModel.GroupHeader)
    case project(SidebarModel.ProjectSection)
    /// `isLast`: the project's last top-level session (the tree's └), or a child that is its parent's last. `nesting`:
    /// what the row is in the hierarchy (#704).
    case session(SidebarModel.Row, project: ProjectID, group: GroupID?, isLast: Bool, nesting: SidebarTreeNesting)

    var id: SidebarRowID {
        switch self {
        case .group(let header): .group(header.id)
        case .project(let section): .project(section.id)
        case .session(let row, _, _, _, _): .session(row.id)
        }
    }

    var slot: SidebarDrop.Slot {
        switch self {
        case .group(let header): SidebarDrop.Slot(id: .group(header.id), project: nil, group: header.id)
        case .project(let section): SidebarDrop.Slot(id: .project(section.id), project: section.id, group: section.group?.id)
        case .session(let row, let project, let group, _, _):
            SidebarDrop.Slot(id: .session(row.id), project: project, group: group, parent: row.isNested ? row.parentID : nil)
        }
    }

    static func rows(of model: SidebarModel) -> [SidebarRow] {
        model.items.flatMap { item -> [SidebarRow] in
            switch item {
            case .group(let header): return [.group(header)]
            case .project(let section):
                // A collapsed project lists no session rows (its header carries the rollup, #894).
                guard !section.isCollapsed else { return [.project(section)] }
                // A collapsed parent's children are not listed either (#704).
                return [.project(section)] + section.visibleRows.map { row in
                    .session(
                        row, project: section.id, group: section.group?.id, isLast: section.isLast(row),
                        nesting: SidebarTreeNesting(row: row, in: section)
                    )
                }
            }
        }
    }
}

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

/// Turns a sidebar drag's hover/drop position into its meaning and `sidebar.apply` ops (#304). Pure: the view hands it
/// the displayed rows (`Slot`s) and the row under the pointer with the pointer's height in it (`hover`), which gives
/// the slot (the row the drop lands before; nil = the end) or a group header to join.
///
/// Rules (approved UX): a project dropped before a group header, or above/below loose projects, is top level (full-width
/// line); among a group's members it joins that group (inset line); dropped among a project's sessions it lands right
/// after that project; dropped on a group header (`intoGroup`) it is appended to the group. A group moves among the
/// top-level entries only (never inside another group). A session moves within its own project only; anywhere else is
/// ignored. Dragging projects and groups needs `projectSort == .manual`, sessions `sessionSort == .manual`.
enum SidebarDrop {
    /// A displayed row: its id, its project (headers: their own; sessions: theirs) and its group (a header: its own).
    struct Slot: Equatable, Sendable {
        let id: SidebarRowID
        let project: ProjectID?
        let group: GroupID?
        /// A nested child's parent (#704); nil for every other row.
        var parent: SessionID?
    }

    /// Where a drop lands.
    enum Target: Equatable, Sendable {
        /// Among the top-level entries, before `before` (nil: the end).
        case topLevel(before: SidebarEntry?)
        /// Into group `group`, before member `before` (nil: its end).
        case group(GroupID, before: ProjectID?)
        /// Within `project`'s sessions, before `before` (nil: the end).
        case session(ProjectID, before: SessionID?)
        /// A nested child dropped outside its parent's run (#704): the move `.session` would make, after the person
        /// confirmed detaching it.
        case detach(ProjectID, before: SessionID?)

        /// The drop detaches a child from its parent: the drop asks first.
        var detaches: Bool {
            if case .detach = self { true } else { false }
        }
    }

    /// The insertion line to draw: above or below `row`, inset (in a group or a project) or full width (top level).
    struct Indicator: Equatable, Sendable {
        enum Edge: Equatable, Sendable { case top, bottom }
        let row: SidebarRowID
        let edge: Edge
        let fullWidth: Bool
    }

    /// Whether `payload`'s kind may be dragged under `layout`'s sort modes (a non-manual sort disables that kind).
    static func canDrag(_ kind: SidebarDragPayload.Kind, in layout: SidebarLayout) -> Bool {
        switch kind {
        case .project, .group: layout.projectSort == .manual
        case .session: layout.sessionSort == .manual
        }
    }

    /// Why dragging `kind` is off (a `.help` line), nil while it is allowed.
    static func disabledHelp(_ kind: SidebarDragPayload.Kind, in layout: SidebarLayout) -> String? {
        guard !canDrag(kind, in: layout) else { return nil }
        return switch kind {
        case .project: String(localized: "Projects are sorted alphabetically: choose Manual in the sort menu to drag them.")
        case .group: String(localized: "Projects are sorted alphabetically: choose Manual in the sort menu to drag groups.")
        case .session: String(localized: "Sessions are sorted by recent activity: choose Manual in the sort menu to drag them.")
        }
    }

    /// The drop target of `dragged` landing before row `before` (nil: after the last row); nil = the drop is ignored.
    static func target(dragging dragged: SidebarRowID, before: SidebarRowID?, rows: [Slot], layout: SidebarLayout) -> Target? {
        guard before != dragged else { return nil }
        let index = before.flatMap { id in rows.firstIndex { $0.id == id } }
        if before != nil, index == nil { return nil }
        switch dragged {
        case .project:
            return projectTarget(before: index, rows: rows)
        case .group(let group):
            return groupTarget(group, before: index, rows: rows, layout: layout)
        case .session(let session):
            return sessionTarget(session, before: index, rows: rows, layout: layout)
        }
    }

    /// The ops for `dragged` dropped on `target` (`layout` = `store.sidebar`); [] for a no-op or a mismatched target.
    static func ops(dragging dragged: SidebarRowID, to target: Target, layout: SidebarLayout) -> [SidebarOp] {
        switch (dragged, target) {
        case (.project(let id), .topLevel(let before)):
            SidebarReorder.ops(moveProject: id, toTopLevelBefore: before, in: layout)
        case (.project(let id), .group(let group, let before)):
            SidebarReorder.ops(moveProject: id, toGroup: group, beforeInGroup: before, in: layout)
        case (.group(let id), .topLevel(let before)):
            SidebarReorder.ops(moveGroup: id, before: before, in: layout)
        case (.session(let id), .session(let project, let before)), (.session(let id), .detach(let project, let before)):
            SidebarReorder.ops(moveSession: id, in: project, before: before, layout: layout)
        default:
            []
        }
    }

    /// The ops for `dragged` dropped before row `before` (nil: the end), allowed only under the matching manual sort.
    static func ops(dragging dragged: SidebarRowID, before: SidebarRowID?, rows: [Slot], layout: SidebarLayout) -> [SidebarOp] {
        guard canDrag(SidebarDragPayload(id: dragged).kind, in: layout),
              let target = target(dragging: dragged, before: before, rows: rows, layout: layout) else { return [] }
        return ops(dragging: dragged, to: target, layout: layout)
    }

    /// The ops for `dragged` dropped onto group `group`'s header: a project is appended to the group; anything else none.
    static func ops(dragging dragged: SidebarRowID, intoGroup group: GroupID, layout: SidebarLayout) -> [SidebarOp] {
        guard case .project(let id) = dragged, canDrag(.project, in: layout) else { return [] }
        return SidebarReorder.ops(moveProject: id, toGroup: group, beforeInGroup: nil, in: layout)
    }

    /// What a drag hovering a row means before it maps to a `Target`: a slot (before that row; nil = the end) or onto
    /// a group header (appended to the group).
    enum Hover: Equatable, Sendable {
        case before(SidebarRowID?)
        case intoGroup(GroupID)
    }

    /// A project hovering a group header below this share of its height joins the group; above it, it lands before
    /// the header (top level).
    static let intoGroupFraction = 0.3

    /// `dragged` hovering `row` at `fraction` of its height (0 = top edge, 1 = bottom edge): its upper half is the slot
    /// before it, its lower half the slot before the next row (nil after the last); a project over a group header's
    /// lower part joins that group. Nil for a row not among `rows`.
    static func hover(dragging dragged: SidebarRowID, over row: SidebarRowID, fraction: Double, rows: [Slot]) -> Hover? {
        guard let index = rows.firstIndex(where: { $0.id == row }) else { return nil }
        if case .group(let group) = row, case .project = dragged, fraction >= intoGroupFraction { return .intoGroup(group) }
        if fraction < 0.5 { return .before(row) }
        return .before(index + 1 < rows.count ? rows[index + 1].id : nil)
    }

    /// The row at height `y` among `rows` that have a frame (`frames`, same space as `y`; rows off screen have none):
    /// the first whose bottom is below `y` (past the last framed row: that row, at its bottom), with `y`'s height in it
    /// (0 = top edge, 1 = bottom edge; the gap above a row counts as its top edge). Nil when no row has a frame.
    static func hit(_ y: CGFloat, frames: [SidebarRowID: CGRect], rows: [Slot]) -> Hit? {
        let placed = rows.compactMap { slot in frames[slot.id].map { (id: slot.id, frame: $0) } }
        guard let last = placed.last else { return nil }
        let hit = placed.first { y < $0.frame.maxY } ?? last
        guard hit.frame.height > 0 else { return Hit(row: hit.id, fraction: 0.5) }
        return Hit(row: hit.id, fraction: min(max(Double((y - hit.frame.minY) / hit.frame.height), 0), 1))
    }

    /// A drag released over its own row is a click that slipped: `.draggable` starts a drag after a pixel or two of
    /// motion, which swallows the click's selection. The session (or project header) to select, nil for a real drop.
    /// Group headers never: their click collapses, an abandoned drag must not.
    static func slippedClick(dragging dragged: SidebarRowID, releasedOver hit: Hit) -> SidebarRowID? {
        guard hit.row == dragged else { return nil }
        if case .group = dragged { return nil }
        return dragged
    }

    /// The row under the pointer and the pointer's height in it (0 = top edge, 1 = bottom edge).
    struct Hit: Equatable, Sendable {
        let row: SidebarRowID
        let fraction: Double
    }

    /// The ops for `dragged` dropped at `hover`, allowed only under the matching manual sort.
    static func ops(dragging dragged: SidebarRowID, at hover: Hover, rows: [Slot], layout: SidebarLayout) -> [SidebarOp] {
        switch hover {
        case .before(let before): ops(dragging: dragged, before: before, rows: rows, layout: layout)
        case .intoGroup(let group): ops(dragging: dragged, intoGroup: group, layout: layout)
        }
    }

    /// The insertion line for `dragged` at `hover`; nil onto a group header (the header is outlined instead) or for an
    /// ignored drop.
    static func indicator(dragging dragged: SidebarRowID, at hover: Hover, rows: [Slot], layout: SidebarLayout) -> Indicator? {
        guard case .before(let before) = hover else { return nil }
        return target(dragging: dragged, before: before, rows: rows, layout: layout).flatMap { indicator(for: $0, rows: rows) }
    }

    /// The line drawn for `target` among `rows`; nil when it has no row to sit against (an empty list).
    static func indicator(for target: Target, rows: [Slot]) -> Indicator? {
        switch target {
        case .topLevel(let before):
            if let before, let row = rows.first(where: { matches($0, before) }) {
                return Indicator(row: row.id, edge: .top, fullWidth: true)
            }
            return rows.last.map { Indicator(row: $0.id, edge: .bottom, fullWidth: true) }
        case .group(let group, let before):
            if let before, rows.contains(where: { $0.id == .project(before) }) {
                return Indicator(row: .project(before), edge: .top, fullWidth: false)
            }
            return rows.last { $0.group == group }.map { Indicator(row: $0.id, edge: .bottom, fullWidth: false) }
        case .session(let project, let before), .detach(let project, let before):
            if let before, rows.contains(where: { $0.id == .session(before) }) {
                return Indicator(row: .session(before), edge: .top, fullWidth: false)
            }
            return rows.last { $0.project == project }.map { Indicator(row: $0.id, edge: .bottom, fullWidth: false) }
        }
    }

    /// The group a project drag is in or about to land in, outlined over its whole extent so dragging into or out of a
    /// group reads at a glance: the group header it hovers, else the group its slot is in; a slot that moves nothing (on
    /// itself) keeps the dragged project's own group; a top-level slot, no hover, a group or session drag, or a
    /// non-manual project sort: none.
    static func highlightedGroup(dragging dragged: SidebarRowID, at hover: Hover?, rows: [Slot], layout: SidebarLayout) -> GroupID? {
        guard case .project(let project) = dragged, canDrag(.project, in: layout), let hover else { return nil }
        switch hover {
        case .intoGroup(let group):
            return group
        case .before(let before):
            switch target(dragging: dragged, before: before, rows: rows, layout: layout) {
            case .group(let group, _): return group
            case .topLevel: return nil
            case .session, .detach, nil: return rows.first { $0.id == .project(project) }?.group
            }
        }
    }

    // MARK: Geometry (the List-level overlay)

    /// How far past a row's edge the line sits when no row is framed on that side.
    static let lineOutset: CGFloat = 3

    /// The height `indicator`'s line is drawn at, in `frames`' space: the middle of the gap between the two rows it sits
    /// between (rows' frames are their content, so the gap is their List insets), never over a row. Nil when its row
    /// has no frame.
    static func lineY(for indicator: Indicator, frames: [SidebarRowID: CGRect], rows: [Slot]) -> CGFloat? {
        guard let frame = frames[indicator.row], let index = rows.firstIndex(where: { $0.id == indicator.row }) else { return nil }
        switch indicator.edge {
        case .top:
            let above = rows[..<index].last { frames[$0.id] != nil }.flatMap { frames[$0.id] }
            return above.map { ($0.maxY + frame.minY) / 2 } ?? frame.minY - lineOutset
        case .bottom:
            let below = rows[(index + 1)...].first { frames[$0.id] != nil }.flatMap { frames[$0.id] }
            return below.map { (frame.maxY + $0.minY) / 2 } ?? frame.maxY + lineOutset
        }
    }

    /// The extent of group `group` among the framed rows: the union of its header's and its framed members' and
    /// sessions' frames; nil when none of its rows is framed.
    static func groupExtent(_ group: GroupID, frames: [SidebarRowID: CGRect], rows: [Slot]) -> CGRect? {
        rows.filter { $0.group == group }.compactMap { frames[$0.id] }.reduce(nil) { extent, frame in extent?.union(frame) ?? frame }
    }

    /// How far the group highlight's ring sits outside its group's extent sideways (visual only): past the hovered
    /// header's own outline, which reaches `SidebarGroupHeader.outlineOutset` past the header's content (the content can
    /// start at the row's edge: VM-measured, glyph x = row x), so the two stay ≥ 3pt apart.
    static let highlightPaddingX: CGFloat = 8
    /// The ring's padding above and below the extent when nothing is close (the outline sits
    /// `SidebarGroupHeader.outlineVerticalInset` inside the header's 22pt content).
    static let highlightPadding: CGFloat = 5
    /// Room the highlight always leaves before a neighbouring row: it takes at most half the gap, less this.
    static let highlightClearance: CGFloat = 1

    /// The highlight drawn for group `group`: its extent padded by `highlightPaddingX` sideways (kept inside `bounds`,
    /// the List) and up/down by `highlightPadding` or as much as the gap to the neighbouring framed row allows (half of
    /// it less `highlightClearance`), so it never reaches the row above or below (e.g. a stacked header 4pt away). Nil
    /// when none of its rows is framed.
    static func highlightBox(_ group: GroupID, frames: [SidebarRowID: CGRect], rows: [Slot], bounds: CGRect) -> CGRect? {
        guard let extent = groupExtent(group, frames: frames, rows: rows),
              let first = rows.firstIndex(where: { $0.group == group }),
              let last = rows.lastIndex(where: { $0.group == group }) else { return nil }
        func padding(gap: CGFloat?) -> CGFloat {
            guard let gap else { return highlightPadding }
            return max(min(highlightPadding, gap / 2 - highlightClearance), 0)
        }
        let above = rows[..<first].reversed().lazy.compactMap { frames[$0.id] }.first
        let below = rows[(last + 1)...].lazy.compactMap { frames[$0.id] }.first
        let top = padding(gap: above.map { extent.minY - $0.maxY })
        let bottom = padding(gap: below.map { $0.minY - extent.maxY })
        let minX = max(extent.minX - highlightPaddingX, bounds.minX)
        let maxX = min(extent.maxX + highlightPaddingX, bounds.maxX)
        return CGRect(x: minX, y: extent.minY - top, width: max(maxX - minX, 0), height: extent.height + top + bottom)
    }

    // MARK: Rules

    /// A project dropped before `rows[index]` (nil: the end).
    private static func projectTarget(before index: Int?, rows: [Slot]) -> Target {
        guard let index else { return .topLevel(before: nil) }
        let row = rows[index]
        switch row.id {
        case .group(let group):
            return .topLevel(before: .group(SidebarGroup(id: group, name: "")))
        case .project(let project):
            if let group = row.group { return .group(group, before: project) }
            return .topLevel(before: .project(project))
        case .session:
            // Among a project's sessions: right after that project, in its container.
            let next = nextHeader(after: index, rows: rows)
            if let group = row.group {
                if let next, case .project(let project) = next.id, next.group == group { return .group(group, before: project) }
                return .group(group, before: nil)
            }
            return .topLevel(before: next.flatMap(entry))
        }
    }

    /// Group `dragged` dropped before `rows[index]` (nil: the end): top level only.
    private static func groupTarget(_ dragged: GroupID, before index: Int?, rows: [Slot], layout: SidebarLayout) -> Target? {
        guard let index else { return .topLevel(before: nil) }
        let row = rows[index]
        guard let group = row.group else {
            // A loose project's header or session: before that project, or (among its sessions) after it.
            if case .session = row.id { return .topLevel(before: nextHeader(after: index, rows: rows).flatMap(entry)) }
            return row.project.map { .topLevel(before: .project($0)) }
        }
        if case .group = row.id { return .topLevel(before: .group(SidebarGroup(id: group, name: ""))) }
        // Inside group `group`: never nested. Its own members: no move; right under the header: before that group;
        // further down: after it.
        guard group != dragged else { return nil }
        if index > 0, rows[index - 1].id == .group(group) { return .topLevel(before: .group(SidebarGroup(id: group, name: ""))) }
        return .topLevel(before: entry(after: group, in: layout))
    }

    /// Session `dragged` dropped before `rows[index]` (nil: the end): within its own project only (#704: a nested child
    /// dropped inside its parent's run only reorders, relative to its siblings; anywhere else it detaches; another row
    /// dropped inside a run lands after the run).
    private static func sessionTarget(_ dragged: SessionID, before index: Int?, rows: [Slot], layout: SidebarLayout) -> Target? {
        guard let source = rows.first(where: { $0.id == .session(dragged) }), let project = source.project else { return nil }
        let end = index ?? rows.count
        // Past the project's last session: the row above the slot (the dragged row aside) belongs to the project.
        let above = rows[..<end].last { $0.id != .session(dragged) }
        if let parent = source.parent, let above, above.id == .session(parent) || above.parent == parent {
            return reorderInRun(dragged, parent: parent, above: above, project: project, rows: rows, layout: layout)
        }
        // A drop inside someone else's run (or the dragged parent's own) lands after that run.
        var index = index
        while let current = index, current < rows.count, let owner = rows[current].parent, owner != source.parent {
            index = rows[(current + 1)...].firstIndex { $0.parent != owner }
        }
        var before: SessionID?
        if let index, case .session(let session) = rows[index].id, rows[index].project == project {
            before = session
        } else {
            let above = rows[..<(index ?? rows.count)].last { $0.id != .session(dragged) }
            // Group headers carry no project, so only the project's header or one of its sessions matches.
            guard let above, above.project == project else { return nil }
        }
        if before == dragged { return nil }
        return source.parent == nil ? .session(project, before: before) : .detach(project, before: before)
    }

    /// A child dropped below its parent or a sibling: before the sibling that follows in the run, else after the last
    /// sibling in the flat order (the one following it there; nil: the end).
    private static func reorderInRun(
        _ dragged: SessionID, parent: SessionID, above: Slot, project: ProjectID, rows: [Slot], layout: SidebarLayout
    ) -> Target? {
        if above.id == .session(parent) {
            let first = rows.first { $0.parent == parent && $0.id != .session(dragged) }
            guard let first, case .session(let sibling) = first.id else { return nil }
            return .session(project, before: sibling)
        }
        guard case .session(let sibling) = above.id, let order = layout.sessionOrder[project],
              let position = order.firstIndex(of: sibling) else { return nil }
        let following = order[(position + 1)...].first { $0 != dragged }
        return .session(project, before: following)
    }

    /// The first header row (group or project) after `index`.
    private static func nextHeader(after index: Int, rows: [Slot]) -> Slot? {
        rows[(index + 1)...].first { if case .session = $0.id { false } else { true } }
    }

    /// The top-level entry a header row stands for: a group header or a loose project (a group member: its group).
    private static func entry(_ slot: Slot) -> SidebarEntry? {
        switch slot.id {
        case .group(let group): .group(SidebarGroup(id: group, name: ""))
        case .project(let project): slot.group.map { .group(SidebarGroup(id: $0, name: "")) } ?? .project(project)
        case .session: nil
        }
    }

    /// The top-level entry after group `group` in `layout` (nil: it is last).
    private static func entry(after group: GroupID, in layout: SidebarLayout) -> SidebarEntry? {
        guard let index = layout.entries.firstIndex(where: { if case .group(let g) = $0 { g.id == group } else { false } }),
              index + 1 < layout.entries.count else { return nil }
        return layout.entries[index + 1]
    }

    private static func matches(_ slot: Slot, _ entry: SidebarEntry) -> Bool {
        switch entry {
        case .group(let group): slot.id == .group(group.id)
        case .project(let project): slot.id == .project(project)
        }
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
