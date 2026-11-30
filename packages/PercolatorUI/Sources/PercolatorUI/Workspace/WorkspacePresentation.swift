import Foundation
import PercolatorClient
import PercolatorProtocol

/// How a client without tab strips (iOS, #435) presents a session's daemon layout: one tab button whose popover lists
/// the open tabs by area (Main, Side, Bottom), the tab(s) shown, and every row action as `layout.apply` ops. Pure, so
/// the rules are tested; the daemon's layout stays the only tab list.
///
/// Compact width shows ONE tab: this device's focus, else main's selection, else the first open tab. Regular width shows
/// main's selection beside one secondary column: the side or bottom region last picked (else side, else bottom), when
/// it has tabs and isn't collapsed.
public struct WorkspacePresentation: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let surface: Surface
        public let region: LayoutRegion
        public let title: String
        public let symbol: String
        public let isExited: Bool
        /// The Diff tab's `+a` / `−d` (as the sidebar words them); nil elsewhere or without changed lines.
        public let added: String?
        public let removed: String?
        public let isShown: Bool
        /// Revealed (#67) while another tab was shown, and not shown since.
        public let isUnseen: Bool
        public let canClose: Bool
        public let canMoveUp: Bool
        public let canMoveDown: Bool
        /// The other regions it can move to.
        public let moveTargets: [LayoutRegion]

        public var id: String { surface.id }
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public let region: LayoutRegion
        public let rows: [Row]
        public var id: String { region.rawValue }
    }

    /// The popover's order.
    public static let regions: [LayoutRegion] = [.main, .side, .bottom]

    public let layout: SessionLayout
    public let sections: [Section]
    public let isCompact: Bool
    public let compactShown: Surface?
    public let mainShown: Surface?
    /// The region the secondary column shows (regular width); nil = no secondary column.
    public let secondaryRegion: LayoutRegion?
    public let secondaryShown: Surface?
    /// Side or bottom has tabs: the column toggle has something to show or hide.
    public let canToggleSecondary: Bool
    /// The unseen marks still standing: shown or closed tabs dropped. Store this back.
    public let prunedUnseen: Set<Surface>
    private let focus: Surface?

    public init(
        session: Session, selection: SurfaceSelection, focus: Surface?, lastSecondary: LayoutRegion?,
        unseen: Set<Surface>, isCompact: Bool
    ) {
        let layout = session.effectiveLayout
        self.layout = layout
        self.isCompact = isCompact
        self.focus = focus
        let resolved = selection.resolved(in: layout)
        let liveFocus = focus.flatMap { layout.region(of: $0) != nil ? $0 : nil }
        compactShown = liveFocus ?? resolved.main ?? Self.regions.lazy.compactMap { layout.surfaces(in: $0).first }.first
        mainShown = resolved.main
        let usable = { (region: LayoutRegion) in !layout.surfaces(in: region).isEmpty && !layout.isCollapsed(region) }
        let secondary = [lastSecondary, .side, .bottom].lazy.compactMap { $0 }.first { $0 != .main && usable($0) }
        secondaryRegion = secondary
        secondaryShown = secondary.flatMap { resolved[$0] }
        canToggleSecondary = !layout.side.isEmpty || !layout.bottom.isEmpty

        let shown: Set<Surface> = isCompact
            ? Set([compactShown].compactMap(\.self))
            : Set([mainShown, secondaryShown].compactMap(\.self))
        let pruned = unseen.filter { layout.region(of: $0) != nil && !shown.contains($0) }
        prunedUnseen = pruned
        let stat = Self.diffStat(session.git)
        sections = Self.regions.compactMap { region in
            let surfaces = layout.surfaces(in: region)
            guard !surfaces.isEmpty else { return nil }
            let rows = surfaces.enumerated().map { index, surface in
                let tab = TabPresentation(surface: surface, session: session)
                let isDiff = surface == .diff
                return Row(
                    surface: surface, region: region, title: tab.title, symbol: tab.symbol, isExited: tab.isExited,
                    added: isDiff ? stat?.added : nil, removed: isDiff ? stat?.removed : nil,
                    isShown: shown.contains(surface), isUnseen: pruned.contains(surface),
                    canClose: session.canClose(surface),
                    canMoveUp: index > 0,
                    canMoveDown: index < surfaces.count - 1,
                    moveTargets: Self.regions.filter { $0 != region }
                )
            }
            return Section(region: region, rows: rows)
        }
    }

    /// The Diff row's `+a −d`, each past 999 as "999+" (a huge diff never widens the row); nil without line changes.
    static func diffStat(_ git: GitSummary?) -> (added: String, removed: String)? {
        guard let git, git.additions > 0 || git.deletions > 0 else { return nil }
        let capped = { (count: Int) in count > 999 ? "999+" : "\(count)" }
        return ("+\(capped(git.additions))", "−\(capped(git.deletions))")
    }

    public var isEmpty: Bool { sections.isEmpty }
    public var hasUnseen: Bool { !prunedUnseen.isEmpty }

    /// The tabs on screen: compact's one, or regular's main + secondary.
    public var shown: Set<Surface> {
        isCompact ? Set([compactShown].compactMap(\.self)) : Set([mainShown, secondaryShown].compactMap(\.self))
    }

    /// The one tab on screen whose surface answers the keyboard (an agent's pending-request shortcuts): the focused tab
    /// while shown, else compact's tab or main's.
    public func holdsSurfaceFocus(_ surface: Surface) -> Bool {
        let fallback = isCompact ? compactShown : mainShown
        return surface == focus.flatMap { shown.contains($0) ? $0 : nil } ?? fallback
    }

    public func row(for surface: Surface) -> Row? {
        sections.lazy.flatMap(\.rows).first { $0.surface == surface }
    }

    /// The unseen marks after a `layout.revealed` of `surface` (already applied to the selection): a tab that isn't on
    /// screen gets its dot; one that is (regular width shows a region's selection) gets none.
    public func unseen(afterRevealing surface: Surface, current: Set<Surface>) -> Set<Surface> {
        guard layout.region(of: surface) != nil, !shown.contains(surface) else { return current }
        return current.union([surface])
    }

    // MARK: Ops

    public func moveUpOps(_ surface: Surface) -> [LayoutOp] {
        guard let row = row(for: surface), row.canMoveUp,
              let index = layout.surfaces(in: row.region).firstIndex(of: surface) else { return [] }
        return TabMove.ops(moving: surface, to: row.region, before: layout.surfaces(in: row.region)[index - 1], in: layout)
    }

    public func moveDownOps(_ surface: Surface) -> [LayoutOp] {
        guard let row = row(for: surface), row.canMoveDown,
              let index = layout.surfaces(in: row.region).firstIndex(of: surface) else { return [] }
        let list = layout.surfaces(in: row.region)
        let before = index + 2 < list.count ? list[index + 2] : nil
        return TabMove.ops(moving: surface, to: row.region, before: before, in: layout)
    }

    public func moveOps(_ surface: Surface, to region: LayoutRegion) -> [LayoutOp] {
        guard row(for: surface)?.moveTargets.contains(region) == true else { return [] }
        return TabMove.ops(moving: surface, to: region, before: nil, in: layout)
    }

    /// A tab other than a terminal (terminals close through `terminal.close`, then `TabClose.emptiedRegion`).
    public func closeOps(_ surface: Surface) -> [LayoutOp] {
        guard row(for: surface)?.canClose == true else { return [] }
        return TabClose.ops(closing: surface, in: layout)
    }

    /// Showing `agent`'s tab for a transcript jump (#1085, the Mac's `WorkspaceActions.openAgentTab`): a closed tab opens
    /// where tabs open (`SessionLayout.openingRegion`, its region shown at regular width), an open one shows (`showOps`).
    /// An archived session's layout can't change: nil unless the tab shows without a change.
    public static func agentJumpOps(_ agent: AgentID, in layout: SessionLayout, isCompact: Bool, isArchived: Bool) -> [LayoutOp]? {
        openOps(.agent(agent), in: layout, isCompact: isCompact, isArchived: isArchived)
    }

    /// Opening `surface` (iOS's Tasks tab from the composer's chip, #926): a closed tab opens where tabs open
    /// (`SessionLayout.openingRegion`), an open one stays where it is; at regular width its region is shown.
    /// An archived session's layout can't change: nil unless the tab shows without a change.
    public static func openOps(_ surface: Surface, in layout: SessionLayout, isCompact: Bool, isArchived: Bool) -> [LayoutOp]? {
        let ops = openOps(surface, in: layout, isCompact: isCompact)
        return isArchived && !ops.isEmpty ? nil : ops
    }

    public static func openOps(_ surface: Surface, in layout: SessionLayout, isCompact: Bool) -> [LayoutOp] {
        guard layout.region(of: surface) == nil else { return showOps(surface, in: layout, isCompact: isCompact) }
        let region = layout.openingRegion(for: surface)
        let reveal: [LayoutOp] = !isCompact && layout.isCollapsed(region) ? [.setCollapsed(region, false)] : []
        return [.openTab(surface, in: region, at: nil)] + reveal
    }

    /// Showing `surface`: at regular width its region must be on screen, so a collapsed side/bottom is revealed first.
    public static func showOps(_ surface: Surface, in layout: SessionLayout, isCompact: Bool) -> [LayoutOp] {
        guard !isCompact, let region = layout.region(of: surface), layout.isCollapsed(region) else { return [] }
        return [.setCollapsed(region, false)]
    }

    /// The secondary column toggle: every side/bottom region with tabs collapses (or reveals); others are left alone.
    public static func secondaryToggleOps(show: Bool, in layout: SessionLayout) -> [LayoutOp] {
        [LayoutRegion.side, .bottom].compactMap { region in
            guard !layout.surfaces(in: region).isEmpty, layout.isCollapsed(region) == show else { return nil }
            return .setCollapsed(region, !show)
        }
    }
}
