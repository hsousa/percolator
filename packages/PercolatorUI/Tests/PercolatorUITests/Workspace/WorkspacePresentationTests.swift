import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct WorkspacePresentationTests {
    static let host = HostID(rawValue: "h")
    static let core = AgentID(host: host, local: "core")
    static let second = AgentID(host: host, local: "second")
    static let zsh = TerminalID(host: host, local: "zsh")
    static let dev = TerminalID(host: host, local: "dev")
    static let done = TerminalID(host: host, local: "done")
    /// A terminal no session has: a focus on a closed tab.
    static let gone = TerminalID(host: host, local: "gone")

    static func session(
        layout: SessionLayout?, git: GitSummary? = GitSummary(branch: "b", additions: 42, deletions: 8)
    ) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "s",
            workspace: .root, status: .idle,
            agents: [
                Agent(id: core, conversationID: nil, previousConversationIDs: []),
                Agent(id: second, conversationID: nil, previousConversationIDs: []),
            ],
            terminals: [
                TerminalInfo(id: zsh, name: "zsh", command: nil, cwd: "/", createdAt: created),
                TerminalInfo(id: dev, name: "dev server", command: "npm run dev", cwd: "/", createdAt: created),
                TerminalInfo(id: done, name: "swift test", command: nil, cwd: "/", state: .exited, createdAt: created),
            ],
            createdAt: created, lastActivityAt: created, layout: layout, git: git
        )
    }

    /// Agent + Files in main, Diff in side, three terminals in bottom; side and bottom shown.
    static let full = SessionLayout(
        main: [.agent(core), .files], bottom: [.terminal(zsh), .terminal(dev), .terminal(done)], side: [.diff],
        bottomCollapsed: false, sideCollapsed: false
    )

    static func presentation(
        _ layout: SessionLayout = full, selection: SurfaceSelection = SurfaceSelection(),
        focus: Surface? = nil, lastSecondary: LayoutRegion? = nil, unseen: Set<Surface> = [], isCompact: Bool = true
    ) -> WorkspacePresentation {
        WorkspacePresentation(
            session: session(layout: layout), selection: selection, focus: focus,
            lastSecondary: lastSecondary, unseen: unseen, isCompact: isCompact
        )
    }

    // MARK: Sections

    @Test func sectionsFollowTheRegionsInOrderAndHideEmptyOnes() {
        let p = Self.presentation()
        #expect(p.sections.map(\.region) == [.main, .side, .bottom])
        #expect(p.sections[0].rows.map(\.surface) == [.agent(Self.core), .files])
        #expect(p.sections[2].rows.map(\.title) == ["zsh", "dev server", "swift test"])
        let noSide = Self.presentation(SessionLayout(main: [.agent(Self.core)], bottom: [.terminal(Self.zsh)]))
        #expect(noSide.sections.map(\.region) == [.main, .bottom])
    }

    @Test func rowsAndSectionsAreIdentifiedBySurfaceAndRegion() {
        let p = Self.presentation()
        #expect(p.sections.map(\.id) == ["main", "side", "bottom"])
        #expect(p.row(for: .diff)?.id == Surface.diff.id)
        #expect(NewTabKind.allCases.map(\.id) == ["terminal", "diff", "files", "simulator", "browser"])
    }

    @Test func aCollapsedRegionStillListsItsTabs() {
        var layout = Self.full
        layout.sideCollapsed = true
        layout.bottomCollapsed = true
        #expect(Self.presentation(layout).sections.map(\.region) == [.main, .side, .bottom])
    }

    @Test func rowsCarryTheDiffStatAndAnExitedTerminal() {
        let p = Self.presentation()
        let diff = p.row(for: .diff)
        #expect(diff?.added == "+42")
        #expect(diff?.removed == "−8")
        #expect(p.row(for: .files)?.added == nil)
        #expect(p.row(for: .terminal(Self.done))?.isExited == true)
        #expect(p.row(for: .terminal(Self.zsh))?.isExited == false)
        let clean = WorkspacePresentation(
            session: Self.session(layout: Self.full, git: GitSummary(branch: "b")),
            selection: SurfaceSelection(), focus: nil, lastSecondary: nil, unseen: [], isCompact: true
        )
        #expect(clean.row(for: .diff)?.added == nil)
    }

    @Test(arguments: [(999, 5, "+999", "−5"), (1_000, 0, "+999+", "−0"), (100_000, 100_000, "+999+", "−999+")])
    func hugeDiffStatsAreCappedAt999(additions: Int, deletions: Int, added: String, removed: String) {
        let stat = WorkspacePresentation.diffStat(GitSummary(branch: "b", additions: additions, deletions: deletions))
        #expect(stat?.added == added && stat?.removed == removed, "\(String(describing: stat))")
        #expect(WorkspacePresentation.diffStat(GitSummary(branch: "b", dirtyFiles: 3)) == nil, "files without a line stat")
        #expect(WorkspacePresentation.diffStat(nil) == nil)
    }

    @Test func anUnknownKindIsListedByItsKind() {
        let unknown = Surface.unknown(kind: "whiteboard", id: "w1")
        let p = Self.presentation(SessionLayout(main: [.agent(Self.core), unknown]))
        #expect(p.row(for: unknown)?.title == "whiteboard")
    }

    @Test func anEmptyLayoutHasNoSectionsAndShowsNothing() {
        let p = Self.presentation(SessionLayout(main: []))
        #expect(p.sections.isEmpty)
        #expect(p.isEmpty)
        #expect(p.compactShown == nil)
        #expect(p.mainShown == nil)
        #expect(p.secondaryRegion == nil)
    }

    // MARK: Compact shown tab

    @Test func compactShowsTheFocusThenMainsSelectionThenTheFirstTab() {
        #expect(Self.presentation(focus: .terminal(Self.dev)).compactShown == .terminal(Self.dev))
        #expect(Self.presentation(selection: SurfaceSelection(main: .files)).compactShown == .files)
        #expect(Self.presentation().compactShown == .agent(Self.core))
        let onlyBottom = SessionLayout(main: [], bottom: [.terminal(Self.zsh)], bottomCollapsed: true)
        #expect(Self.presentation(onlyBottom).compactShown == .terminal(Self.zsh))
    }

    @Test func aClosedFocusOrSelectionFallsBack() {
        let p = Self.presentation(selection: SurfaceSelection(main: .settings), focus: .terminal(Self.gone))
        #expect(p.compactShown == .agent(Self.core))
    }

    @Test func compactMarksOnlyTheShownTab() {
        let p = Self.presentation(focus: .diff)
        #expect(p.sections.flatMap(\.rows).filter(\.isShown).map(\.surface) == [.diff])
        #expect(p.shown == [.diff])
    }

    // MARK: Surface focus

    /// Two surfaces on screen bind the pending-request shortcuts once: only one holds focus.
    @Test func oneShownTabHoldsTheSurfaceFocus() {
        let first = Surface.agent(Self.core)
        let beside = Surface.agent(Self.second)
        let layout = SessionLayout(main: [first], side: [beside], sideCollapsed: false)
        let holders = { (p: WorkspacePresentation) in [first, beside].filter(p.holdsSurfaceFocus) }
        #expect(holders(Self.presentation(layout, isCompact: false)) == [first])
        #expect(holders(Self.presentation(layout, focus: beside, isCompact: false)) == [beside])
        #expect(holders(Self.presentation(layout, focus: .terminal(Self.gone), isCompact: false)) == [first])
        #expect(holders(Self.presentation(layout)) == [first])
        #expect(holders(Self.presentation(layout, focus: beside)) == [beside])
        var collapsed = layout
        collapsed.sideCollapsed = true
        #expect(holders(Self.presentation(collapsed, focus: beside, isCompact: false)) == [first], "a hidden tab")
    }

    // MARK: Regular columns

    @Test func regularShowsMainsSelectionAndTheLastPickedSecondaryRegion() {
        let selection = SurfaceSelection(main: .files, bottom: .terminal(Self.dev), side: .diff)
        let side = Self.presentation(selection: selection, isCompact: false)
        #expect(side.mainShown == .files)
        #expect(side.secondaryRegion == .side)
        #expect(side.secondaryShown == .diff)
        let bottom = Self.presentation(selection: selection, lastSecondary: .bottom, isCompact: false)
        #expect(bottom.secondaryRegion == .bottom)
        #expect(bottom.secondaryShown == .terminal(Self.dev))
        #expect(bottom.shown == [.files, .terminal(Self.dev)])
        #expect(bottom.sections.flatMap(\.rows).filter(\.isShown).map(\.surface) == [.files, .terminal(Self.dev)])
    }

    @Test func theSecondaryColumnSkipsCollapsedAndEmptyRegions() {
        var layout = Self.full
        layout.sideCollapsed = true
        #expect(Self.presentation(layout, lastSecondary: .side, isCompact: false).secondaryRegion == .bottom)
        layout.bottomCollapsed = true
        let hidden = Self.presentation(layout, isCompact: false)
        #expect(hidden.secondaryRegion == nil)
        #expect(hidden.secondaryShown == nil)
        #expect(hidden.canToggleSecondary)
        let noSecondary = Self.presentation(SessionLayout(main: [.agent(Self.core)], sideCollapsed: false), isCompact: false)
        #expect(noSecondary.secondaryRegion == nil)
        #expect(!noSecondary.canToggleSecondary)
    }

    @Test func theToggleCollapsesOrRevealsEveryNonEmptySecondaryRegion() {
        #expect(WorkspacePresentation.secondaryToggleOps(show: false, in: Self.full) == [
            .setCollapsed(.side, true), .setCollapsed(.bottom, true),
        ])
        var collapsed = Self.full
        collapsed.sideCollapsed = true
        collapsed.bottomCollapsed = true
        #expect(WorkspacePresentation.secondaryToggleOps(show: true, in: collapsed) == [
            .setCollapsed(.side, false), .setCollapsed(.bottom, false),
        ])
        // An empty region is left alone; one already as asked sends nothing.
        let onlySide = SessionLayout(main: [.agent(Self.core)], side: [.diff], bottomCollapsed: true, sideCollapsed: false)
        #expect(WorkspacePresentation.secondaryToggleOps(show: false, in: onlySide) == [.setCollapsed(.side, true)])
        #expect(WorkspacePresentation.secondaryToggleOps(show: true, in: onlySide).isEmpty)
    }

    @Test func showingATabInACollapsedRegionRevealsItOnlyAtRegularWidth() {
        var layout = Self.full
        layout.bottomCollapsed = true
        #expect(WorkspacePresentation.showOps(.terminal(Self.zsh), in: layout, isCompact: false) == [.setCollapsed(.bottom, false)])
        #expect(WorkspacePresentation.showOps(.terminal(Self.zsh), in: layout, isCompact: true).isEmpty)
        #expect(WorkspacePresentation.showOps(.agent(Self.core), in: layout, isCompact: false).isEmpty)
        #expect(WorkspacePresentation.showOps(.settings, in: layout, isCompact: false).isEmpty)
    }

    // MARK: Transcript jump (#1085)

    @Test func aJumpShowsAnOpenAgentTabRevealingItsRegionAtRegularWidth() {
        var layout = SessionLayout(main: [.files], side: [.agent(Self.second)], sideCollapsed: true)
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: layout, isCompact: false, isArchived: false)
            == [.setCollapsed(.side, false)])
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: layout, isCompact: true, isArchived: false) == [])
        layout.sideCollapsed = false
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: layout, isCompact: false, isArchived: false) == [])
    }

    @Test func aJumpOpensAClosedAgentTabWhereTabsOpen() {
        let layout = SessionLayout(main: [.agent(Self.core)])
        let region = layout.openingRegion(for: .agent(Self.second))
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: layout, isCompact: true, isArchived: false)
            == [.openTab(.agent(Self.second), in: region, at: nil)])
    }

    @Test func aJumpOpensAClosedAgentTabInACollapsedRegionShown() {
        let layout = SessionLayout(main: [.files], side: [.diff], sideCollapsed: true)
        let ops = WorkspacePresentation.agentJumpOps(Self.second, in: layout, isCompact: false, isArchived: false)
        let region = layout.openingRegion(for: .agent(Self.second))
        let reveal: [LayoutOp] = layout.isCollapsed(region) ? [.setCollapsed(region, false)] : []
        #expect(ops == [.openTab(.agent(Self.second), in: region, at: nil)] + reveal)
    }

    /// An archived session's layout can't change: only a tab already showing (or shown by a selection) is jumped to.
    @Test func anArchivedSessionJumpsOnlyToATabThatShows() {
        let open = SessionLayout(main: [.agent(Self.core)], side: [.agent(Self.second)], sideCollapsed: true)
        #expect(WorkspacePresentation.agentJumpOps(Self.core, in: open, isCompact: false, isArchived: true) == [])
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: open, isCompact: true, isArchived: true) == [])
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: open, isCompact: false, isArchived: true) == nil)
        let closed = SessionLayout(main: [.agent(Self.core)])
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: closed, isCompact: true, isArchived: true) == nil)
    }

    /// #926: the composer's tasks chip on iOS opens the agent's Tasks tab where tabs open (#666: side), its region shown at
    /// regular width; an open one only shows.
    @Test func aTasksTabOpensWhereTabsOpenAndAnOpenOneShows() {
        let tasks = Surface.tasks(Self.core)
        let closed = SessionLayout(main: [.agent(Self.core)], sideCollapsed: true)
        #expect(closed.openingRegion(for: tasks) == .side)
        #expect(WorkspacePresentation.openOps(tasks, in: closed, isCompact: false)
            == [.openTab(tasks, in: .side, at: nil), .setCollapsed(.side, false)])
        #expect(WorkspacePresentation.openOps(tasks, in: closed, isCompact: true) == [.openTab(tasks, in: .side, at: nil)])
        // Another agent's Tasks tab is not this one's.
        let others = SessionLayout(main: [.agent(Self.core)], side: [.tasks(Self.second)], sideCollapsed: false)
        #expect(WorkspacePresentation.openOps(tasks, in: others, isCompact: false) == [.openTab(tasks, in: .side, at: nil)])

        let open = SessionLayout(main: [.agent(Self.core)], side: [tasks], sideCollapsed: true)
        #expect(WorkspacePresentation.openOps(tasks, in: open, isCompact: false) == [.setCollapsed(.side, false)])
        #expect(WorkspacePresentation.openOps(tasks, in: open, isCompact: true).isEmpty)
        // Moved to main by the person: it stays there.
        #expect(WorkspacePresentation.openOps(tasks, in: SessionLayout(main: [.agent(Self.core), tasks]), isCompact: false).isEmpty)
    }

    /// An archived session's layout can't change: its Tasks tab opens only when it shows without a change.
    @Test func anArchivedSessionShowsOnlyATasksTabThatShows() {
        let tasks = Surface.tasks(Self.core)
        let closed = SessionLayout(main: [.agent(Self.core)])
        #expect(WorkspacePresentation.openOps(tasks, in: closed, isCompact: true, isArchived: true) == nil)
        let hidden = SessionLayout(main: [.agent(Self.core)], side: [tasks], sideCollapsed: true)
        #expect(WorkspacePresentation.openOps(tasks, in: hidden, isCompact: true, isArchived: true) == [])
        #expect(WorkspacePresentation.openOps(tasks, in: hidden, isCompact: false, isArchived: true) == nil)
        #expect(WorkspacePresentation.openOps(tasks, in: closed, isCompact: true, isArchived: false) == [.openTab(tasks, in: .side, at: nil)])
    }

    // MARK: Title menu (#1262)

    @Test func theTitleNamesTheShownPane() {
        let compact = Self.presentation(focus: .terminal(Self.dev))
        #expect(compact.titleRow?.surface == .terminal(Self.dev))
        #expect(compact.titleRow?.title == "dev server")
        #expect(compact.titleRow?.symbol == compact.row(for: .terminal(Self.dev))?.symbol)
        // Regular width: main's pane (the split's own titles come with the local split).
        let regular = Self.presentation(selection: SurfaceSelection(main: .files, side: .diff), isCompact: false)
        #expect(regular.titleRow?.surface == .files)
        // Main empty at regular width: the secondary column's pane.
        let sideOnly = Self.presentation(SessionLayout(main: [], side: [.diff], sideCollapsed: false), isCompact: false)
        #expect(sideOnly.titleRow?.surface == .diff)
        #expect(Self.presentation(SessionLayout(main: [])).titleRow == nil)
    }

    @Test func aRowsDetailCarriesTheDiffStatExitedAndANewReveal() {
        let p = Self.presentation(focus: .agent(Self.core), unseen: [.diff, .terminal(Self.done)])
        #expect(p.row(for: .diff)?.detail == "New · +42 −8")
        #expect(p.row(for: .terminal(Self.done))?.detail == "New · Exited")
        #expect(p.row(for: .terminal(Self.zsh))?.detail == nil)
        #expect(p.row(for: .agent(Self.core))?.detail == nil)
    }

    @Test func aShownRowIsCheckedInsteadOfItsSymbol() {
        let p = Self.presentation(focus: .files)
        #expect(p.row(for: .files)?.menuSymbol == "checkmark")
        let zsh = p.row(for: .terminal(Self.zsh))
        #expect(zsh?.menuSymbol == zsh?.symbol)
    }

    @Test func theTitleSaysWhenATabWasRevealed() {
        let p = Self.presentation(focus: .agent(Self.core))
        let title = p.titleRow?.title ?? ""
        #expect(p.titleAccessibilityLabel == "Tabs, \(title)")
        let revealed = Self.presentation(focus: .agent(Self.core), unseen: [.diff])
        #expect(revealed.titleAccessibilityLabel == "Tabs, \(title), new tab revealed")
        #expect(Self.presentation(SessionLayout(main: [])).titleAccessibilityLabel == "Tabs")
    }

    @Test func theSubtitleNamesTheSessionThenItsProjectAndAtRegularWidthItsHost() {
        #expect(WorkspacePresentation.subtitle(session: "fix", project: "demo", host: "Mac", isCompact: true) == "fix · demo")
        #expect(WorkspacePresentation.subtitle(session: "fix", project: "demo", host: "Mac", isCompact: false) == "fix · demo · Mac")
        #expect(WorkspacePresentation.subtitle(session: "fix", project: nil, host: "Mac", isCompact: true) == "fix")
    }

    // MARK: Reveal dots

    @Test func aRevealOfAHiddenTabMarksItUnseenUntilShown() {
        let p = Self.presentation(focus: .agent(Self.core))
        let unseen = p.unseen(afterRevealing: .diff, current: [])
        #expect(unseen == [.diff])
        let marked = Self.presentation(focus: .agent(Self.core), unseen: unseen)
        #expect(marked.row(for: .diff)?.isUnseen == true)
        #expect(marked.hasUnseen)
        // Revealing the tab already shown marks nothing.
        #expect(p.unseen(afterRevealing: .agent(Self.core), current: []).isEmpty)
        // Showing it clears the dot; so does closing it.
        let shown = Self.presentation(focus: .diff, unseen: unseen)
        #expect(shown.prunedUnseen.isEmpty)
        #expect(shown.row(for: .diff)?.isUnseen == false)
        #expect(Self.presentation(SessionLayout(main: [.agent(Self.core)]), unseen: [.diff]).prunedUnseen.isEmpty)
    }

    @Test func aRevealAtRegularWidthShowsTheTabSoNoDot() {
        let selection = SurfaceSelection(main: .agent(Self.core), side: .diff)
        let p = Self.presentation(selection: selection, isCompact: false)
        #expect(p.unseen(afterRevealing: .diff, current: []).isEmpty)
    }

    // MARK: Row actions

    @Test func closeFollowsTheSessionsRule() {
        let p = Self.presentation()
        #expect(p.row(for: .agent(Self.core))?.canClose == false)
        #expect(p.row(for: .diff)?.canClose == true)
    }

    @Test func moveUpAndDownStayInTheRegionAndStopAtItsEdges() {
        let p = Self.presentation()
        let zsh = p.row(for: .terminal(Self.zsh))
        let dev = p.row(for: .terminal(Self.dev))
        let done = p.row(for: .terminal(Self.done))
        #expect(zsh?.canMoveUp == false)
        #expect(zsh?.canMoveDown == true)
        #expect(done?.canMoveDown == false)
        #expect(p.moveUpOps(.terminal(Self.dev)) == TabMove.ops(
            moving: .terminal(Self.dev), to: .bottom, before: .terminal(Self.zsh), in: Self.full))
        #expect(p.moveDownOps(.terminal(Self.zsh)) == TabMove.ops(
            moving: .terminal(Self.zsh), to: .bottom, before: .terminal(Self.done), in: Self.full))
        #expect(p.moveDownOps(.terminal(Self.dev)) == TabMove.ops(
            moving: .terminal(Self.dev), to: .bottom, before: nil, in: Self.full))
        #expect(!(p.moveDownOps(.terminal(Self.dev)).isEmpty))
        #expect(dev?.canMoveUp == true)
        #expect(p.moveUpOps(.terminal(Self.zsh)).isEmpty)
    }

    @Test func moveTargetsAreTheOtherRegions() {
        let p = Self.presentation()
        #expect(p.row(for: .diff)?.moveTargets == [.main, .bottom])
        #expect(p.row(for: .files)?.moveTargets == [.side, .bottom])
        #expect(p.moveOps(.diff, to: .main) == TabMove.ops(moving: .diff, to: .main, before: nil, in: Self.full))
    }

    /// #893: a retired Home tab from an older layout moves and closes like any other; nothing is pinned above it.
    @Test func aRetiredHomeTabIsOrdinary() {
        let home = Surface.unknown(kind: "home", id: nil)
        let p = Self.presentation(SessionLayout(main: [home, .agent(Self.core)]))
        #expect(p.row(for: home)?.canMoveUp == false)
        #expect(p.row(for: home)?.canMoveDown == true)
        #expect(p.row(for: home)?.canClose == true)
        #expect(p.row(for: home)?.moveTargets == [.side, .bottom])
        #expect(p.row(for: .agent(Self.core))?.canMoveUp == true)
    }

    @Test func closeOpsCollapseAnEmptiedRegion() {
        let p = Self.presentation()
        #expect(p.closeOps(.diff) == [.closeTab(.diff), .setCollapsed(.side, true), .setFraction(.side, 0.5)])
        #expect(p.closeOps(.agent(Self.core)).isEmpty)
    }
}
