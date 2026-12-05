import Foundation
import PercolatorClient
import PercolatorProtocol

/// How a client without tab strips (iOS, #435) presents a session's daemon layout: a title menu per pane (#1262) naming
/// the tab it shows and listing the open tabs by area (Main, Side, Bottom), the pane(s) shown, and every row action as
/// `layout.apply` ops. Pure, so the rules are tested; the daemon's layout stays the only tab list.
///
/// One pane shows this device's focus, else main's selection, else the first open tab. The split (#1263) is local
/// (`SessionSplit` in `ClientSceneState`, never the daemon's collapse or fractions): any two open tabs, shown by default
/// at `WorkspaceWidth.isWide`, else only once started; never when the workspace is narrower than two minimum panes.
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
        /// What the tab says about itself under its title (a browser page's host); nil = nothing of its own.
        public let subtitle: String?

        public var id: String { surface.id }

        /// The title menu row's second line (#1262): a reveal's "New", the Diff tab's stat, an exited terminal.
        public var detail: String? {
            let stat = added.flatMap { added in removed.map { "\(added) \($0)" } }
            let parts = [
                isUnseen ? String(localized: "New", bundle: #bundle) : nil, stat,
                isExited ? String(localized: "Exited", bundle: #bundle) : nil,
            ].compactMap(\.self)
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        /// A menu row can't draw a trailing checkmark: a shown tab is checked in place of its symbol.
        public var menuSymbol: String { isShown ? "checkmark" : symbol }
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public let region: LayoutRegion
        public let rows: [Row]
        public var id: String { region.rawValue }
    }

    /// The title menu's order.
    public static let regions: [LayoutRegion] = [.main, .side, .bottom]

    /// The split on screen: a tab per half and the right half's share of the width.
    public struct Split: Equatable, Sendable {
        public let left: Surface
        public let right: Surface
        public let rightFraction: Double

        public subscript(side: SplitSide) -> Surface { side == .left ? left : right }
    }

    public let layout: SessionLayout
    public let sections: [Section]
    public let width: WorkspaceWidth
    /// The one pane's tab while no split shows: the focus, else main's selection, else the first open tab.
    public let single: Surface?
    /// The split on screen; nil = one pane.
    public let split: Split?
    /// The pair a split shows (stored, else the default: the agent beside the last side or bottom tab), shown or not.
    public let pair: Split?
    /// A split fits: two open tabs and room for two minimum panes ("Split With ▸").
    public let canSplit: Bool
    /// The ◫ button: at `WorkspaceWidth.isWide` when a split fits.
    public let showsSplitToggle: Bool
    /// The unseen marks still standing: shown or closed tabs dropped. Store this back.
    public let prunedUnseen: Set<Surface>
    /// The stored split (nil = none yet).
    public let stored: SessionSplit?
    private let focus: Surface?
    /// The default split's left tab: the agent.
    private let agentPick: Surface?

    public init(
        session: Session, selection: SurfaceSelection, focus: Surface?, lastSecondary: LayoutRegion?,
        unseen: Set<Surface>, split stored: SessionSplit?, width: WorkspaceWidth
    ) {
        let layout = session.effectiveLayout
        self.layout = layout
        self.width = width
        self.stored = stored
        let resolved = selection.resolved(in: layout)
        let isOpen = { (surface: Surface) in layout.region(of: surface) != nil }
        let liveFocus = focus.flatMap { isOpen($0) ? $0 : nil }
        self.focus = liveFocus
        let open = Self.regions.flatMap { layout.surfaces(in: $0) }
        single = liveFocus ?? resolved.main ?? open.first

        let agent: Surface? = {
            if case .agent? = resolved.main { return resolved.main }
            return open.first { if case .agent = $0 { true } else { false } } ?? resolved.main ?? open.first
        }()
        agentPick = agent
        let secondary = [lastSecondary, .side, .bottom].lazy.compactMap { $0 }.filter { $0 != .main }
            .compactMap { resolved[$0] }.first
        let pair = Self.pair(stored: stored, open: open, agent: agent, secondary: secondary, isOpen: isOpen)
            .map { Split(left: $0.0, right: $0.1, rightFraction: WorkspaceSplitGeometry.clamped(
                stored?.rightFraction ?? WorkspaceSplitGeometry.defaultRightFraction, width: width.workspace)) }
        self.pair = pair
        canSplit = pair != nil && width.fitsSplit
        showsSplitToggle = canSplit && width.isWide
        split = canSplit && (stored?.isShown ?? width.isWide) ? pair : nil

        let shown: Set<Surface> = split.map { Set([$0.left, $0.right]) } ?? Set([single].compactMap(\.self))
        let pruned = unseen.filter { isOpen($0) && !shown.contains($0) }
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
                    moveTargets: Self.regions.filter { $0 != region },
                    subtitle: Self.subtitle(of: surface, in: session)
                )
            }
            return Section(region: region, rows: rows)
        }
    }

    /// The stored pair where both tabs are open; a closed half takes the default's (the agent left; right the last
    /// side or bottom tab, else the next open one). Nil with fewer than two open tabs.
    private static func pair(
        stored: SessionSplit?, open: [Surface], agent: Surface?, secondary: Surface?, isOpen: (Surface) -> Bool
    ) -> (Surface, Surface)? {
        guard open.count >= 2 else { return nil }
        let keptRight = stored?.right.flatMap { isOpen($0) ? $0 : nil }
        let keptLeft = stored?.left.flatMap { isOpen($0) && $0 != keptRight ? $0 : nil }
        guard let left = keptLeft ?? ([agent].compactMap(\.self) + open).first(where: { $0 != keptRight }) else { return nil }
        let right = keptRight.flatMap { $0 != left ? $0 : nil }
            ?? ([secondary].compactMap(\.self) + open).first { $0 != left }
        return right.map { (left, $0) }
    }

    /// The Diff row's `+a −d`, each past 999 as "999+" (a huge diff never widens the row); nil without line changes.
    static func diffStat(_ git: GitSummary?) -> (added: String, removed: String)? {
        guard let git, git.additions > 0 || git.deletions > 0 else { return nil }
        let capped = { (count: Int) in count > 999 ? "999+" : "\(count)" }
        return ("+\(capped(git.additions))", "−\(capped(git.deletions))")
    }

    /// The tab `pane` shows: a half of the split, or (nil) the one pane (the split's left while one shows). Nil with no
    /// tab, or a half without a split.
    public func surface(in pane: SplitSide?) -> Surface? {
        guard let pane else { return split?.left ?? single }
        return split?[pane]
    }

    /// A pane's title menu (#1262): the tab it shows.
    public func titleRow(for pane: SplitSide?) -> Row? { surface(in: pane).flatMap(row(for:)) }

    /// A pane's title menu label: what it is, the tab it shows, and a reveal waiting (the chevron's dot, drawn on the
    /// one pane's or the left half's menu).
    public func titleAccessibilityLabel(for pane: SplitSide?) -> String {
        let name = switch pane {
        case nil: String(localized: "Tabs", bundle: #bundle)
        case .left?: String(localized: "Left Tabs", bundle: #bundle)
        case .right?: String(localized: "Right Tabs", bundle: #bundle)
        }
        let parts = [
            name, titleRow(for: pane)?.title,
            hasUnseen && pane != .right ? String(localized: "new tab revealed", bundle: #bundle) : nil,
        ]
        return parts.compactMap(\.self).joined(separator: ", ")
    }

    /// "Split With ▸": the tabs not on screen.
    public var splitCandidates: [Row] { sections.flatMap(\.rows).filter { !$0.isShown } }

    /// The nav bar's subtitle under the title menu: the session, its project, and at regular width its host.
    public static func subtitle(session: String, project: String?, host: String, isCompact: Bool) -> String {
        [session, project, isCompact ? nil : host].compactMap(\.self).joined(separator: " · ")
    }

    /// The title menu's second line for `pane`: what its tab says about itself (`Row.subtitle`, or `published` by its
    /// surface: a simulator's device), else the session line under the left or one pane's title; the right half's
    /// says nothing of the session.
    public func subtitle(for pane: SplitSide?, published: String?, sessionLine: String) -> String? {
        titleRow(for: pane)?.subtitle ?? published ?? (pane == .right ? nil : sessionLine)
    }

    private static func subtitle(of surface: Surface, in session: Session) -> String? {
        guard case .browser(let id) = surface else { return nil }
        return TabPresentation.browserSubtitle(session.browserTabs?.first { $0.id == id })
    }

    public var isEmpty: Bool { sections.isEmpty }
    public var hasUnseen: Bool { !prunedUnseen.isEmpty }

    /// The tabs on screen: the one pane's, or the split's two.
    public var shown: Set<Surface> { split.map { Set([$0.left, $0.right]) } ?? Set([single].compactMap(\.self)) }

    /// The one tab on screen whose surface answers the keyboard (an agent's pending-request shortcuts): the focused tab
    /// while shown, else the one pane's or the split's left.
    public func holdsSurfaceFocus(_ surface: Surface) -> Bool {
        surface == focus.flatMap { shown.contains($0) ? $0 : nil } ?? self.surface(in: nil)
    }

    public func row(for surface: Surface) -> Row? {
        sections.lazy.flatMap(\.rows).first { $0.surface == surface }
    }

    /// The unseen marks after a `layout.revealed` of `surface` (already applied to the selection) that didn't split
    /// (`splitAfterRevealing`): a tab that isn't on screen gets its dot; one that is gets none.
    public func unseen(afterRevealing surface: Surface, current: Set<Surface>) -> Set<Surface> {
        guard layout.region(of: surface) != nil, !shown.contains(surface) else { return current }
        return current.union([surface])
    }

    // MARK: Split (#1263): each returns the `SessionSplit` to store, nil = nothing to change

    /// A reveal (#67) at `WorkspaceWidth.isWide` splits beside the agent (a shown split takes it in its right half),
    /// unless the person closed the split in this session; nil = only the dot (narrow, closed, on screen, or no room).
    /// It leaves the width to decide (`isShown` nil, unless the person showed it by hand): a narrower window hides it.
    public func splitAfterRevealing(_ surface: Surface) -> SessionSplit? {
        guard layout.region(of: surface) != nil, !shown.contains(surface), width.isWide, width.fitsSplit,
              stored?.userClosed != true else { return nil }
        var next = stored ?? SessionSplit()
        if next.isShown != true { next.isShown = nil }
        if let split {
            next.left = split.left
            next.right = surface
        } else if surface == agentPick {
            // The one pane shows another tab (a shown one returned above): it goes beside the agent.
            next.left = surface
            next.right = single
        } else {
            next.left = agentPick
            next.right = surface
        }
        return next
    }

    /// The person shows `surface` in `pane` (its title menu's row); the other half's tab swaps over.
    public func splitShowing(_ surface: Surface, in pane: SplitSide) -> SessionSplit? {
        guard let split, layout.region(of: surface) != nil, split[pane] != surface else { return nil }
        var next = pinned(split)
        if split[pane.other] == surface { next[pane.other] = split[pane] }
        next[pane] = surface
        return next
    }

    /// "Split With ▸": the one pane's tab left, `surface` right; opened by hand, so the closed mark goes.
    public func splitStarting(with surface: Surface) -> SessionSplit? {
        guard canSplit, split == nil, let single, surface != single, layout.region(of: surface) != nil else { return nil }
        var next = stored ?? SessionSplit()
        next.isShown = true
        next.userClosed = false
        next.left = single
        next.right = surface
        return next
    }

    /// The ◫ button: hides a shown split (marked closed) or shows the session's last one (the mark goes).
    public func splitToggled() -> SessionSplit? {
        guard let pair, canSplit else { return nil }
        var next = pinned(pair)
        next.isShown = split == nil
        next.userClosed = split != nil
        return next
    }

    /// Swap Sides.
    public func splitSwapped() -> SessionSplit? {
        guard let split else { return nil }
        var next = pinned(split)
        next.left = split.right
        next.right = split.left
        return next
    }

    /// Show Alone, Close Split or a fling past the minimum: the split hides, marked closed. The caller focuses the tab
    /// kept (`split[pane]`), which the one pane then shows.
    public func splitClosed() -> SessionSplit? {
        guard let split else { return nil }
        var next = pinned(split)
        next.isShown = false
        next.userClosed = true
        return next
    }

    /// A divider drag's end or a VoiceOver step: the right half's share, clamped.
    public func splitResized(_ rightFraction: Double) -> SessionSplit? {
        guard let split else { return nil }
        var next = pinned(split)
        next.rightFraction = WorkspaceSplitGeometry.clamped(rightFraction, width: width.workspace)
        return next
    }

    /// A tab opened from inside the workspace (a file link, the tasks chip, New Tab…, a jump) while a split shows: it
    /// takes the right half unless it is on screen.
    public func splitPlacing(_ surface: Surface) -> SessionSplit? {
        guard let split, !shown.contains(surface) else { return nil }
        var next = pinned(split)
        next.right = surface
        return next
    }

    /// The stored state with the halves as shown (a default or refilled half becomes the stored one).
    private func pinned(_ split: Split) -> SessionSplit {
        var next = stored ?? SessionSplit()
        next.left = split.left
        next.right = split.right
        return next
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
    /// where tabs open (`openOps`), an open one shows without a layout change.
    /// An archived session's layout can't change: nil unless the tab shows without a change.
    public static func agentJumpOps(_ agent: AgentID, in layout: SessionLayout, isArchived: Bool) -> [LayoutOp]? {
        openOps(.agent(agent), in: layout, isArchived: isArchived)
    }

    /// Opening `surface` (iOS's Tasks tab from the composer's chip, #926): a closed tab opens where tabs open
    /// (`SessionLayout.openingRegion`; a collapsed region is shown, as for a tab opened on the Mac). An open one stays
    /// where it is with no layout change: showing a tab is this device's alone (#1263).
    /// An archived session's layout can't change: nil unless nothing changes.
    public static func openOps(_ surface: Surface, in layout: SessionLayout, isArchived: Bool) -> [LayoutOp]? {
        let ops = openOps(surface, in: layout)
        return isArchived && !ops.isEmpty ? nil : ops
    }

    public static func openOps(_ surface: Surface, in layout: SessionLayout) -> [LayoutOp] {
        guard layout.region(of: surface) == nil else { return [] }
        let region = layout.openingRegion(for: surface)
        let reveal: [LayoutOp] = layout.isCollapsed(region) ? [.setCollapsed(region, false)] : []
        return [.openTab(surface, in: region, at: nil)] + reveal
    }
}

/// A half of the iOS split (#1263).
public enum SplitSide: String, Sendable, CaseIterable {
    case left, right

    public var other: SplitSide { self == .left ? .right : .left }
}

extension SessionSplit {
    public subscript(side: SplitSide) -> Surface? {
        get { side == .left ? left : right }
        set { if side == .left { left = newValue } else { right = newValue } }
    }
}
