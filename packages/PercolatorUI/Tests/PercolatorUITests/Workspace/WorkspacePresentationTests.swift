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

    /// An iPhone in portrait: no room for a split.
    static let narrow = WorkspaceWidth(window: 402, workspace: 402)
    /// An iPhone in landscape: room for a split, below the threshold.
    static let phoneLandscape = WorkspaceWidth(window: 874, workspace: 874)
    /// An iPad in landscape: a split by default.
    static let wide = WorkspaceWidth(window: 1194, workspace: 1000)

    static func presentation(
        _ layout: SessionLayout = full, selection: SurfaceSelection = SurfaceSelection(),
        focus: Surface? = nil, lastSecondary: LayoutRegion? = nil, unseen: Set<Surface> = [],
        split: SessionSplit? = nil, width: WorkspaceWidth = narrow
    ) -> WorkspacePresentation {
        WorkspacePresentation(
            session: session(layout: layout), selection: selection, focus: focus,
            lastSecondary: lastSecondary, unseen: unseen, split: split, width: width
        )
    }

    // MARK: Rows

    /// #1284: one flat list, no area names: main's tabs, then side's, then bottom's.
    @Test func rowsListEveryTabInRegionOrderWithoutAreas() {
        let p = Self.presentation()
        #expect(p.rows.map(\.surface) == [
            .agent(Self.core), .files, .diff, .terminal(Self.zsh), .terminal(Self.dev), .terminal(Self.done),
        ])
        #expect(p.rows.suffix(3).map(\.title) == ["zsh", "dev server", "swift test"])
        let noSide = Self.presentation(SessionLayout(main: [.agent(Self.core)], bottom: [.terminal(Self.zsh)]))
        #expect(noSide.rows.map(\.surface) == [.agent(Self.core), .terminal(Self.zsh)])
    }

    @Test func rowsAreIdentifiedBySurface() {
        let p = Self.presentation()
        #expect(p.row(for: .diff)?.id == Surface.diff.id)
        #expect(NewTabKind.allCases.map(\.id) == ["terminal", "diff", "files", "simulator", "browser"])
    }

    @Test func aCollapsedRegionStillListsItsTabs() {
        var layout = Self.full
        layout.sideCollapsed = true
        layout.bottomCollapsed = true
        #expect(Self.presentation(layout).rows.count == 6)
    }

    /// #1284: New Tab ▸ lists only what it can open: an open Diff or Files is hidden (it's in the list above).
    @Test func newTabListsTheKindsTheSessionCanOpen() {
        #expect(Self.presentation().newTabKinds == [.terminal, .simulator, .browser])
        #expect(Self.presentation(SessionLayout(main: [.agent(Self.core)])).newTabKinds == NewTabKind.allCases)
        #expect(Self.presentation(SessionLayout(main: [.agent(Self.core)], side: [.files])).newTabKinds
            == [.terminal, .diff, .simulator, .browser])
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
            selection: SurfaceSelection(), focus: nil, lastSecondary: nil, unseen: [], split: nil, width: Self.narrow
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

    @Test func anEmptyLayoutHasNoRowsAndShowsNothing() {
        let p = Self.presentation(SessionLayout(main: []))
        #expect(p.rows.isEmpty)
        #expect(p.isEmpty)
        #expect(p.single == nil)
        #expect(p.split == nil)
        #expect(p.pair == nil)
    }

    // MARK: A project's workspace (#1636)

    /// The store leads its layout with Overview: shown first, never closed; any other tab closes as in a session.
    @Test func aWorkspaceOpensOnOverviewWhichNeverCloses() {
        let layout = SessionLayout(main: [.overview, .agent(Self.core)], side: [.diff])
        let first = Self.presentation(layout)
        #expect(first.single == .overview && !first.isEmpty)
        #expect(first.titleRow(for: nil)?.title == "Overview" && first.closableRow(for: nil) == nil)
        let chat = Self.presentation(layout, focus: .agent(Self.core))
        #expect(chat.closableRow(for: nil)?.surface == .agent(Self.core))
        #expect(chat.rows.map(\.surface) == [.overview, .agent(Self.core), .diff])
        // A split closes only the half that isn't Overview.
        let split = Self.presentation(layout, split: SessionSplit(isShown: true, left: .overview, right: .diff), width: Self.wide)
        #expect(split.closableRow(for: .left) == nil && split.closableRow(for: .right)?.surface == .diff)
        // The last other tab gone: Overview.
        #expect(Self.presentation(SessionLayout(main: [.overview]), focus: .agent(Self.core)).single == .overview)
    }

    @Test func aWorkspacesLineNamesItsProjectOnce() {
        var workspace = Self.session(layout: SessionLayout(main: [.overview]))
        workspace.name = "demo"
        #expect(WorkspacePresentation.subtitle(of: workspace, project: "demo", host: "Studio", isCompact: true) == "demo")
        #expect(WorkspacePresentation.subtitle(of: workspace, project: "demo", host: "Studio", isCompact: false) == "demo · Studio")
        let session = Self.session(layout: Self.full)
        #expect(WorkspacePresentation.subtitle(of: session, project: "demo", host: "Studio", isCompact: true) == "s · demo")
    }

    // MARK: One pane

    @Test func onePaneShowsTheFocusThenMainsSelectionThenTheFirstTab() {
        #expect(Self.presentation(focus: .terminal(Self.dev)).single == .terminal(Self.dev))
        #expect(Self.presentation(selection: SurfaceSelection(main: .files)).single == .files)
        #expect(Self.presentation().single == .agent(Self.core))
        let onlyBottom = SessionLayout(main: [], bottom: [.terminal(Self.zsh)], bottomCollapsed: true)
        #expect(Self.presentation(onlyBottom).single == .terminal(Self.zsh))
    }

    @Test func aClosedFocusOrSelectionFallsBack() {
        let p = Self.presentation(selection: SurfaceSelection(main: .settings), focus: .terminal(Self.gone))
        #expect(p.single == .agent(Self.core))
    }

    @Test func onePaneMarksOnlyTheShownTab() {
        let p = Self.presentation(focus: .diff)
        #expect(p.rows.filter(\.isShown).map(\.surface) == [.diff])
        #expect(p.shown == [.diff])
        #expect(p.split == nil)
    }

    // MARK: Surface focus

    /// Two surfaces on screen bind the pending-request shortcuts once: only one holds focus.
    @Test func oneShownTabHoldsTheSurfaceFocus() {
        let first = Surface.agent(Self.core)
        let beside = Surface.agent(Self.second)
        let layout = SessionLayout(main: [first], side: [beside], sideCollapsed: true)
        let holders = { (p: WorkspacePresentation) in [first, beside].filter(p.holdsSurfaceFocus) }
        #expect(holders(Self.presentation(layout, width: Self.wide)) == [first])
        #expect(holders(Self.presentation(layout, focus: beside, width: Self.wide)) == [beside])
        #expect(holders(Self.presentation(layout, focus: .terminal(Self.gone), width: Self.wide)) == [first])
        #expect(holders(Self.presentation(layout)) == [first])
        #expect(holders(Self.presentation(layout, focus: beside)) == [beside])
        let closed = SessionSplit(isShown: false)
        #expect(holders(Self.presentation(layout, focus: beside, split: closed, width: Self.wide)) == [beside])
        let other = SessionSplit(isShown: true, left: first, right: .terminal(Self.zsh))
        let three = SessionLayout(main: [first], bottom: [.terminal(Self.zsh)], side: [beside])
        #expect(holders(Self.presentation(three, focus: beside, split: other, width: Self.wide)) == [first], "a hidden tab")
    }

    // MARK: Split (#1263)

    @Test func theWidthThresholdIs900AndASplitNeedsTwoMinimumPanes() {
        #expect(WorkspaceWidth(window: 900, workspace: 600).isWide)
        #expect(!WorkspaceWidth(window: 899, workspace: 899).isWide)
        #expect(WorkspaceWidth(window: 669, workspace: 560).fitsSplit)
        #expect(!WorkspaceWidth(window: 669, workspace: 559).fitsSplit)
    }

    @Test func wideDefaultsToTheAgentBesideTheLastSideOrBottomTab() {
        let p = Self.presentation(selection: SurfaceSelection(main: .files, bottom: .terminal(Self.dev)), width: Self.wide)
        #expect(p.split == .init(left: .agent(Self.core), right: .diff, rightFraction: 0.5))
        #expect(p.shown == [.agent(Self.core), .diff])
        let bottom = Self.presentation(
            selection: SurfaceSelection(bottom: .terminal(Self.dev)), lastSecondary: .bottom, width: Self.wide)
        #expect(bottom.split?.right == .terminal(Self.dev))
        // The daemon's collapse is the Mac's: iOS pairs any open tabs.
        var collapsed = Self.full
        collapsed.sideCollapsed = true
        collapsed.bottomCollapsed = true
        #expect(Self.presentation(collapsed, width: Self.wide).split?.right == .diff)
        // No side or bottom tab: the next open one.
        #expect(Self.presentation(SessionLayout(main: [.files, .agent(Self.core)]), width: Self.wide).split
            == .init(left: .agent(Self.core), right: .files, rightFraction: 0.5))
    }

    /// #1284: ◫ is the only way into a split, so it shows wherever one fits, below the 900 pt default too.
    @Test func belowTheThresholdOnePaneUntilTheToggleStartsASplit() {
        let landscape = Self.presentation(width: Self.phoneLandscape)
        #expect(landscape.split == nil)
        #expect(landscape.canSplit)
        #expect(landscape.showsSplitToggle)
        let started = Self.presentation(split: landscape.splitToggled(), width: Self.phoneLandscape)
        #expect(started.split == .init(left: .agent(Self.core), right: .diff, rightFraction: 0.5))
        // A portrait iPhone has no room: no split, even a stored one.
        let portrait = Self.presentation(split: SessionSplit(isShown: true), width: Self.narrow)
        #expect(portrait.split == nil)
        #expect(!portrait.canSplit)
        #expect(portrait.single == .agent(Self.core))
    }

    @Test func oneOpenTabNeverSplits() {
        let p = Self.presentation(SessionLayout(main: [.agent(Self.core)]), split: SessionSplit(isShown: true), width: Self.wide)
        #expect(p.split == nil)
        #expect(p.pair == nil)
        #expect(!p.canSplit)
        #expect(!p.showsSplitToggle)
        #expect(p.splitToggled() == nil)
    }

    /// A wide window whose detail can't hold two panes (a wide sidebar): no ◫, as it couldn't show a split.
    @Test func theToggleNeedsRoomForTwoPanes() {
        let cramped = Self.presentation(width: WorkspaceWidth(window: 1000, workspace: 500))
        #expect(cramped.split == nil)
        #expect(!cramped.showsSplitToggle)
        #expect(cramped.splitToggled() == nil)
    }

    @Test func anyTwoOpenTabsPairWhateverTheirRegion() {
        let split = SessionSplit(isShown: true, left: .terminal(Self.zsh), right: .terminal(Self.dev))
        let p = Self.presentation(split: split, width: Self.phoneLandscape)
        #expect(p.split?.left == .terminal(Self.zsh))
        #expect(p.split?.right == .terminal(Self.dev))
        #expect(p.titleRow(for: .left)?.surface == .terminal(Self.zsh))
        #expect(p.titleRow(for: .right)?.title == "dev server")
        #expect(p.titleRow(for: nil)?.surface == .terminal(Self.zsh), "the left half is the primary pane")
    }

    @Test func aClosedHalfTakesTheDefaultsTab() {
        let goneRight = SessionSplit(isShown: true, left: .files, right: .terminal(Self.gone))
        #expect(Self.presentation(split: goneRight, width: Self.wide).split?.right == .diff)
        let goneLeft = SessionSplit(isShown: true, left: .terminal(Self.gone), right: .diff)
        #expect(Self.presentation(split: goneLeft, width: Self.wide).split?.left == .agent(Self.core))
        // The default left is the stored right: the next open tab takes the left.
        let agentRight = SessionSplit(isShown: true, left: .terminal(Self.gone), right: .agent(Self.core))
        let p = Self.presentation(split: agentRight, width: Self.wide)
        #expect(p.split?.left == .files)
        #expect(p.split?.right == .agent(Self.core))
    }

    @Test func theRatioIsClampedToBothMinimums() {
        #expect(WorkspaceSplitGeometry.clamped(0.4, width: 1000) == 0.4)
        #expect(WorkspaceSplitGeometry.clamped(0.1, width: 1000) == 0.28)
        #expect(WorkspaceSplitGeometry.clamped(0.95, width: 1000) == 0.72)
        #expect(WorkspaceSplitGeometry.clamped(.nan, width: 1000) == 0.5)
        #expect(WorkspaceSplitGeometry.clamped(0.2, width: 400) == 0.5, "no room for two panes")
        #expect(WorkspaceSplitGeometry.rightWidth(0.4, width: 1000) == 400)
        let p = Self.presentation(split: SessionSplit(rightFraction: 0.05), width: Self.wide)
        #expect(p.split?.rightFraction == WorkspaceSplitGeometry.minimumPane / Self.wide.workspace)
        #expect(p.splitResized(2)?.rightFraction == 1 - WorkspaceSplitGeometry.minimumPane / Self.wide.workspace)
    }

    @Test func aDragFollowsTheFingerAndAFlingPastTheMinimumCloses() {
        // 1000 pt, right half 400: dragging 100 right leaves it 300.
        #expect(WorkspaceSplitGeometry.live(from: 0.4, translation: 100, width: 1000) == 0.3)
        #expect(WorkspaceSplitGeometry.live(from: 0.4, translation: 300, width: 1000) == 0.28, "clamped while dragging")
        #expect(WorkspaceSplitGeometry.dragEnd(from: 0.4, translation: 100, predicted: 110, width: 1000) == .resize(0.3))
        #expect(WorkspaceSplitGeometry.dragEnd(from: 0.4, translation: 60, predicted: 200, width: 1000)
            == .close(keeping: .left))
        #expect(WorkspaceSplitGeometry.dragEnd(from: 0.4, translation: -100, predicted: -400, width: 1000)
            == .close(keeping: .right))
        #expect(WorkspaceSplitGeometry.dragEnd(from: 0.4, translation: -100, predicted: -300, width: 1000) == .resize(0.5))
    }

    @Test func aDragNearHalfSnapsOntoIt() {
        // 1000 pt: within 12 pt of the middle the divider sits on it, as the Mac's side divider does.
        #expect(WorkspaceSplitGeometry.live(from: 0.4, translation: -90, width: 1000) == 0.5)
        #expect(WorkspaceSplitGeometry.live(from: 0.4, translation: -112, width: 1000) == 0.5, "exactly 12 pt")
        #expect(abs(WorkspaceSplitGeometry.live(from: 0.4, translation: -113, width: 1000) - 0.513) < 1e-9, "13 pt off: left")
        #expect(WorkspaceSplitGeometry.dragEnd(from: 0.4, translation: -95, predicted: -100, width: 1000) == .resize(0.5))
        #expect(WorkspaceSplitGeometry.isSnapped(0.5))
        #expect(!WorkspaceSplitGeometry.isSnapped(0.4))
    }

    @Test func aHalfsTitleTakesTheRoomItsControlsLeave() {
        #expect(WorkspaceSplitGeometry.titleWidth(half: 320, controls: 100, gap: 6) == 214)
        #expect(WorkspaceSplitGeometry.titleWidth(half: 320, controls: 0, gap: 6) == 320, "no controls: no gap")
        #expect(WorkspaceSplitGeometry.titleWidth(half: 80, controls: 100, gap: 6) == 0, "never negative")
    }

    /// An open Duo in portrait (669 pt): its status bar keeps the bar's content 134 pt from the trailing edge.
    @Test func theRightHalfEndsBeforeWhatTheWindowKeepsTheBarClearOf() {
        #expect(WorkspaceSplitGeometry.rightHalfEnd(paneMaxX: 669, barMaxX: 535) == 535, "an open Duo's status bar")
        #expect(WorkspaceSplitGeometry.rightHalfEnd(paneMaxX: 669, barMaxX: 669) == 669, "nothing there")
        #expect(WorkspaceSplitGeometry.rightHalfEnd(paneMaxX: 500, barMaxX: 653) == 500, "the pane ends first")
        #expect(WorkspaceSplitGeometry.rightHalfEnd(paneMaxX: 0, barMaxX: 535) == 0, "not measured yet")
        #expect(WorkspaceSplitGeometry.rightHalfEnd(paneMaxX: 669, barMaxX: 0) == 669, "no window yet")
    }

    /// An open Duo's right half (about 185 pt short of the status bar) gives ◫ up for its title; a roomy half keeps it.
    @Test func aTightRightHalfDropsTheSplitToggle() {
        let toggle = 44.0 + 8
        #expect(!WorkspaceSplitGeometry.showsSplitToggle(half: 185, controls: 90, toggle: toggle, gap: 16))
        #expect(WorkspaceSplitGeometry.showsSplitToggle(half: 400, controls: 90, toggle: toggle, gap: 16))
        #expect(WorkspaceSplitGeometry.showsSplitToggle(half: 120 + 90 + toggle + 16, controls: 90, toggle: toggle, gap: 16), "exactly the minimum")
        #expect(WorkspaceSplitGeometry.showsSplitToggle(half: 200, controls: 0, toggle: toggle, gap: 16), "no controls")
        #expect(WorkspaceSplitGeometry.showsSplitToggle(half: 0, controls: 90, toggle: toggle, gap: 16), "not measured yet")
    }

    /// #1284: the one pane's title lines align leading once the system pushed the menu off the bar's centre.
    @Test func aTitlePushedOffCentreAlignsLeading() {
        #expect(WorkspaceSplitGeometry.titleIsCentered(midX: 233, barMidX: 233))
        #expect(WorkspaceSplitGeometry.titleIsCentered(midX: 233.6, barMidX: 233), "rounding")
        #expect(!WorkspaceSplitGeometry.titleIsCentered(midX: 85, barMidX: 233), "pushed leading by the controls")
    }

    @Test func voiceOverAdjustsInStepsWithinTheMinimums() {
        #expect(WorkspaceSplitGeometry.adjusted(0.4, increment: true, width: 1000) == 0.5)
        #expect(abs(WorkspaceSplitGeometry.adjusted(0.4, increment: false, width: 1000) - 0.3) < 1e-9)
        #expect(WorkspaceSplitGeometry.adjusted(0.3, increment: false, width: 1000) == 0.28)
        #expect(WorkspaceSplitGeometry.adjusted(0.72, increment: true, width: 1000) == 0.72)
        #expect(WorkspaceSplitGeometry.percent(0.4, width: 1000) == 40)
    }

    @Test func theToggleHidesMarkingClosedAndShowsTheLastSplit() {
        let shown = Self.presentation(split: SessionSplit(left: .files, right: .terminal(Self.zsh)), width: Self.wide)
        let hidden = shown.splitToggled()
        #expect(hidden == SessionSplit(isShown: false, left: .files, right: .terminal(Self.zsh), userClosed: true))
        let p = Self.presentation(split: hidden, width: Self.wide)
        #expect(p.split == nil)
        #expect(p.showsSplitToggle)
        #expect(p.splitToggled() == SessionSplit(isShown: true, left: .files, right: .terminal(Self.zsh)))
    }

    @Test func showingATabInAHalfSwapsWhenTheOtherHalfHasIt() {
        let p = Self.presentation(width: Self.wide)
        #expect(p.splitShowing(.files, in: .right) == SessionSplit(left: .agent(Self.core), right: .files))
        #expect(p.splitShowing(.agent(Self.core), in: .right) == SessionSplit(left: .diff, right: .agent(Self.core)))
        #expect(p.splitShowing(.diff, in: .right) == nil, "already there")
        #expect(Self.presentation().splitShowing(.files, in: .left) == nil, "no split")
        #expect(p.splitSwapped() == SessionSplit(left: .diff, right: .agent(Self.core)))
        var stored = SessionSplit(left: .files)
        stored[.right] = .diff
        #expect(stored[.left] == .files && stored[.right] == .diff)
        #expect(p.split?[.right] == .diff && SplitSide.right.other == .left)
    }

    @Test func closingKeepsTheHalvesAndMarksClosed() {
        let p = Self.presentation(split: SessionSplit(rightFraction: 0.3), width: Self.wide)
        #expect(p.splitClosed() == SessionSplit(
            isShown: false, left: .agent(Self.core), right: .diff, rightFraction: 0.3, userClosed: true))
        #expect(Self.presentation().splitClosed() == nil)
    }

    @Test func aTabOpenedInsideASplitTakesTheRightHalf() {
        let p = Self.presentation(width: Self.wide)
        #expect(p.splitPlacing(.terminal(Self.zsh)) == SessionSplit(left: .agent(Self.core), right: .terminal(Self.zsh)))
        #expect(p.splitPlacing(.diff) == nil)
        #expect(Self.presentation().splitPlacing(.diff) == nil, "one pane: focus shows it")
    }

    // MARK: Transcript jump (#1085)

    @Test func aJumpShowsAnOpenAgentTabWithoutALayoutChange() {
        let layout = SessionLayout(main: [.files], side: [.agent(Self.second)], sideCollapsed: true)
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: layout, isArchived: false) == [])
    }

    @Test func aJumpOpensAClosedAgentTabWhereTabsOpenShowingItsRegion() {
        let layout = SessionLayout(main: [.files], side: [.diff], sideCollapsed: true)
        let ops = WorkspacePresentation.agentJumpOps(Self.second, in: layout, isArchived: false)
        let region = layout.openingRegion(for: .agent(Self.second))
        let reveal: [LayoutOp] = layout.isCollapsed(region) ? [.setCollapsed(region, false)] : []
        #expect(ops == [.openTab(.agent(Self.second), in: region, at: nil)] + reveal)
    }

    /// An archived session's layout can't change: only an open tab is jumped to.
    @Test func anArchivedSessionJumpsOnlyToAnOpenTab() {
        let open = SessionLayout(main: [.agent(Self.core)], side: [.agent(Self.second)], sideCollapsed: true)
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: open, isArchived: true) == [])
        let closed = SessionLayout(main: [.agent(Self.core)])
        #expect(WorkspacePresentation.agentJumpOps(Self.second, in: closed, isArchived: true) == nil)
    }

    /// #926: the composer's tasks chip on iOS opens the agent's Tasks tab where tabs open (#666: side); an open one only
    /// shows, never touching the daemon's collapse (#1263).
    @Test func aTasksTabOpensWhereTabsOpenAndAnOpenOneShows() {
        let tasks = Surface.tasks(Self.core)
        let closed = SessionLayout(main: [.agent(Self.core)], sideCollapsed: true)
        #expect(closed.openingRegion(for: tasks) == .side)
        #expect(WorkspacePresentation.openOps(tasks, in: closed) == [.openTab(tasks, in: .side, at: nil), .setCollapsed(.side, false)])
        let others = SessionLayout(main: [.agent(Self.core)], side: [.tasks(Self.second)], sideCollapsed: false)
        #expect(WorkspacePresentation.openOps(tasks, in: others) == [.openTab(tasks, in: .side, at: nil)])
        let open = SessionLayout(main: [.agent(Self.core)], side: [tasks], sideCollapsed: true)
        #expect(WorkspacePresentation.openOps(tasks, in: open).isEmpty)
        #expect(WorkspacePresentation.openOps(tasks, in: closed, isArchived: true) == nil)
        #expect(WorkspacePresentation.openOps(tasks, in: open, isArchived: true) == [])
    }

    // MARK: Title menu (#1262)

    @Test func theTitleNamesThePanesTab() {
        let one = Self.presentation(focus: .terminal(Self.dev))
        #expect(one.titleRow(for: nil)?.surface == .terminal(Self.dev))
        #expect(one.titleRow(for: nil)?.title == "dev server")
        #expect(one.titleRow(for: nil)?.symbol == one.row(for: .terminal(Self.dev))?.symbol)
        #expect(one.titleRow(for: .right) == nil, "no split")
        let split = Self.presentation(width: Self.wide)
        #expect(split.titleRow(for: .left)?.surface == .agent(Self.core))
        #expect(split.titleRow(for: .right)?.surface == .diff)
        #expect(Self.presentation(SessionLayout(main: [])).titleRow(for: nil) == nil)
    }

    @Test func aRowsDetailCarriesTheDiffStatExitedAndANewReveal() {
        let p = Self.presentation(focus: .agent(Self.core), unseen: [.diff, .terminal(Self.done)])
        #expect(p.row(for: .diff)?.detail == "New · +42 −8")
        #expect(p.row(for: .terminal(Self.done))?.detail == "New · Exited")
        #expect(p.row(for: .terminal(Self.zsh))?.detail == nil)
        #expect(p.row(for: .agent(Self.core))?.detail == nil)
    }

    /// #1422: a panel tab's row names it by its manifest title and symbol and carries its badge (as the tab draws it,
    /// "99+" capped) on the second line, after a reveal's "New".
    @Test func aPanelRowCarriesItsTitleSymbolAndBadge() {
        let prs = PanelTabID(host: Self.host, local: "prs")
        let bare = PanelTabID(host: Self.host, local: "bare")
        var session = Self.session(layout: SessionLayout(main: [.agent(Self.core), .panel(prs), .panel(bare)]))
        session.panelTabs = [
            PanelTab(id: prs, panel: "prs", title: "Pull requests", symbol: "arrow.triangle.pull",
                     badge: PanelBadge(text: "150", role: .attention)),
            PanelTab(id: bare, panel: "bare"),
        ]
        let p = WorkspacePresentation(
            session: session, selection: SurfaceSelection(), focus: .agent(Self.core), lastSecondary: nil,
            unseen: [.panel(prs)], split: nil, width: Self.narrow)
        #expect(p.row(for: .panel(prs))?.title == "Pull requests")
        #expect(p.row(for: .panel(prs))?.symbol == "arrow.triangle.pull")
        #expect(p.row(for: .panel(prs))?.detail == "New · 99+")
        #expect(p.row(for: .panel(bare))?.title == "bare")
        #expect(p.row(for: .panel(bare))?.detail == nil)
    }

    @Test func aShownRowIsCheckedInsteadOfItsSymbol() {
        let p = Self.presentation(focus: .files)
        #expect(p.row(for: .files)?.menuSymbol == "checkmark")
        let zsh = p.row(for: .terminal(Self.zsh))
        #expect(zsh?.menuSymbol == zsh?.symbol)
    }

    @Test func theTitleSaysWhichPaneAndWhenATabWasRevealed() {
        let p = Self.presentation(focus: .agent(Self.core))
        let title = p.titleRow(for: nil)?.title ?? ""
        #expect(p.titleAccessibilityLabel(for: nil) == "Tabs, \(title)")
        let revealed = Self.presentation(focus: .agent(Self.core), unseen: [.diff])
        #expect(revealed.titleAccessibilityLabel(for: nil) == "Tabs, \(title), new tab revealed")
        #expect(Self.presentation(SessionLayout(main: [])).titleAccessibilityLabel(for: nil) == "Tabs")
        let split = Self.presentation(unseen: [.files], width: Self.wide)
        #expect(split.titleAccessibilityLabel(for: .left) == "Left Tabs, \(title), new tab revealed")
        #expect(split.titleAccessibilityLabel(for: .right) == "Right Tabs, Diff")
    }

    @Test func theSubtitleNamesTheSessionThenItsProjectAndAtRegularWidthItsHost() {
        #expect(WorkspacePresentation.subtitle(session: "fix", project: "demo", host: "Mac", isCompact: true) == "fix · demo")
        #expect(WorkspacePresentation.subtitle(session: "fix", project: "demo", host: "Mac", isCompact: false) == "fix · demo · Mac")
        #expect(WorkspacePresentation.subtitle(session: "fix", project: nil, host: "Mac", isCompact: true) == "fix")
    }

    /// A pane's second line: its tab's own (a browser page's host under its title, a simulator's device published by
    /// its surface), else the session line on the left or one pane; the right half says nothing of the session.
    @Test func aPanesSubtitleIsItsTabsOwnElseTheSessionLine() {
        let browser = BrowserTabID(host: Self.host, local: "b")
        var session = Self.session(layout: SessionLayout(main: [.agent(Self.core)], side: [.browser(browser)]))
        session.browserTabs = [BrowserTab(id: browser, url: "https://www.snout.care/pricing", title: "Snout · Pricing")]
        let split = SessionSplit(isShown: true, left: .agent(Self.core), right: .browser(browser))
        let p = WorkspacePresentation(
            session: session, selection: SurfaceSelection(), focus: nil, lastSecondary: nil, unseen: [], split: split,
            width: Self.wide)
        #expect(p.titleRow(for: .right)?.title == "Snout · Pricing")
        #expect(p.subtitle(for: .right, published: nil, sessionLine: "s · p") == "snout.care")
        #expect(p.subtitle(for: .left, published: nil, sessionLine: "s · p") == "s · p")
        #expect(p.subtitle(for: .left, published: "iPhone 17 Pro", sessionLine: "s · p") == "iPhone 17 Pro")
        // No page title: the title already is the host, so no second line of its own; the right half then has none.
        session.browserTabs = [BrowserTab(id: browser, url: "https://www.snout.care/")]
        let untitled = WorkspacePresentation(
            session: session, selection: SurfaceSelection(), focus: nil, lastSecondary: nil, unseen: [], split: split,
            width: Self.wide)
        #expect(untitled.titleRow(for: .right)?.title == "www.snout.care")
        #expect(untitled.subtitle(for: .right, published: nil, sessionLine: "s · p") == nil)
        // A page titled as its host says it once.
        #expect(TabPresentation.browserSubtitle(BrowserTab(id: browser, url: "https://snout.care/", title: "snout.care")) == nil)
    }

    // MARK: Reveal dots and auto-split (#67, #1263)

    @Test func aRevealOfAHiddenTabMarksItUnseenUntilShown() {
        let p = Self.presentation(focus: .agent(Self.core))
        #expect(p.splitAfterRevealing(.diff) == nil, "narrow: only the dot")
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

    @Test func aRevealOfATabInTheSplitMarksNothing() {
        let p = Self.presentation(width: Self.wide)
        #expect(p.unseen(afterRevealing: .diff, current: []).isEmpty)
        #expect(p.splitAfterRevealing(.diff) == nil)
    }

    @Test func aWideRevealSplitsBesideTheAgent() {
        let shown = Self.presentation(width: Self.wide)
        // The width still decides: a reveal never pins the split shown, so a narrower window (a Duo turned to
        // portrait) hides it again.
        #expect(shown.splitAfterRevealing(.terminal(Self.zsh))
            == SessionSplit(left: .agent(Self.core), right: .terminal(Self.zsh)))
        let revealed = Self.presentation(split: shown.splitAfterRevealing(.terminal(Self.zsh)), width: Self.wide)
        #expect(revealed.split?.right == .terminal(Self.zsh))
        let turned = Self.presentation(split: shown.splitAfterRevealing(.terminal(Self.zsh)), width: Self.phoneLandscape)
        #expect(turned.split == nil)
        // One pane showing Files (the person never closed the split).
        let one = Self.presentation(focus: .files, split: SessionSplit(isShown: false), width: Self.wide)
        #expect(one.splitAfterRevealing(.diff) == SessionSplit(left: .agent(Self.core), right: .diff))
        #expect(one.splitAfterRevealing(.agent(Self.core)) == SessionSplit(left: .agent(Self.core), right: .files))
        // A split the person showed by hand stays shown.
        let byHand = Self.presentation(split: SessionSplit(isShown: true), width: Self.wide)
        #expect(byHand.splitAfterRevealing(.terminal(Self.zsh))?.isShown == true)
        // The agent shown alone: a reveal of it changes nothing.
        #expect(Self.presentation(focus: .agent(Self.core), split: SessionSplit(isShown: false), width: Self.wide)
            .splitAfterRevealing(.agent(Self.core)) == nil)
    }

    @Test func aRevealAfterThePersonClosedTheSplitOnlyDots() {
        let closed = Self.presentation(split: SessionSplit(isShown: false, userClosed: true), width: Self.wide)
        #expect(closed.splitAfterRevealing(.diff) == nil)
        #expect(closed.unseen(afterRevealing: .diff, current: []) == [.diff])
        // Opening one by hand clears the mark: reveals split again.
        let reopened = Self.presentation(split: closed.splitToggled(), width: Self.wide)
        #expect(reopened.stored?.userClosed == false)
        #expect(reopened.splitAfterRevealing(.terminal(Self.zsh))?.right == .terminal(Self.zsh))
    }

    // MARK: Agents (#1454)

    static func agents(_ agents: [Agent], layout: SessionLayout, focus: Surface? = nil, split: SessionSplit? = nil, width: WorkspaceWidth = narrow)
        -> WorkspacePresentation {
        var session = session(layout: layout)
        session.agents = agents
        return WorkspacePresentation(
            session: session, selection: SurfaceSelection(), focus: focus, lastSecondary: nil, unseen: [], split: split, width: width,
            providers: [ProviderInfo(id: .claude, displayName: "Claude", available: true)], now: Date(timeIntervalSince1970: 0))
    }

    /// Each agent's tab says its own state, under its name and to VoiceOver, and always shows its provider's mark.
    @Test func anAgentsTabSaysItsOwnStateBesideItsProvidersMark() throws {
        var working = Agent(id: Self.core, conversationID: nil, previousConversationIDs: [])
        working.turn = .running
        let idle = Agent(id: Self.second, conversationID: nil, previousConversationIDs: [])
        let p = Self.agents([working, idle], layout: SessionLayout(main: [.agent(Self.core), .agent(Self.second)]))
        let first = try #require(p.row(for: .agent(Self.core))), second = try #require(p.row(for: .agent(Self.second)))
        #expect(first.state == .working && first.providerIcon != nil)
        #expect(first.detail == "Working")
        #expect(p.titleAccessibilityLabel(for: nil) == "Tabs, \(first.title), Working")
        #expect(second.state == nil && second.detail == nil)
        #expect(second.providerIcon != nil)
        #expect(p.row(for: .diff) == nil)
    }

    // MARK: Programs (#1394)

    private static func running(
        _ program: [String]?, state: TerminalState = .running, focus: Surface, unseen: Set<Surface> = [],
        split: SessionSplit? = nil, width: WorkspaceWidth = narrow
    ) -> WorkspacePresentation {
        var session = session(layout: full)
        session.terminals[0].program = program
        session.terminals[0].state = state
        return WorkspacePresentation(
            session: session, selection: SurfaceSelection(), focus: focus, lastSecondary: nil, unseen: unseen, split: split,
            width: width)
    }

    @Test func aTerminalsTitleShowsItsProgramAndNamesItToVoiceOver() throws {
        let p = Self.running(["nvim"], focus: .terminal(Self.zsh))
        let row = try #require(p.titleRow(for: nil))
        #expect(row.programIcon != nil && row.programIcon == ProgramIcon.resolve(["nvim"]))
        #expect(row.title == "zsh")
        #expect(p.titleAccessibilityLabel(for: nil) == "Tabs, zsh, running nvim")
        // On screen: the menu row keeps its checkmark, and still names the program.
        #expect(row.menuProgramIcon == nil && row.menuSymbol == "checkmark")
        #expect(row.menuAccessibilityLabel == "zsh, running nvim")
    }

    @Test func aTerminalInASplitsRightHalfNamesItsProgram() {
        let split = SessionSplit(isShown: true, left: .agent(Self.core), right: .terminal(Self.zsh))
        let p = Self.running(["nvim"], focus: .agent(Self.core), split: split, width: Self.wide)
        #expect(p.titleAccessibilityLabel(for: .right) == "Right Tabs, zsh, running nvim")
    }

    @Test func aMenuRowShowsItsTerminalsProgramAndSaysItsDetail() throws {
        let zsh = Surface.terminal(Self.zsh)
        let row = try #require(Self.running(["nvim"], focus: .files, unseen: [zsh]).row(for: zsh))
        #expect(row.menuProgramIcon != nil && row.menuProgramIcon == ProgramIcon.resolve(["nvim"]))
        #expect(row.menuAccessibilityLabel == "zsh, running nvim, New")
        #expect(row.detail == "New", "the program is no visible text")
    }

    /// A program without an icon keeps the terminal glyph and is still named; a prompt, an exited shell and any other tab
    /// have neither.
    @Test func withoutAKnownProgramARowKeepsItsSymbol() throws {
        let zsh = Surface.terminal(Self.zsh)
        let unknown = try #require(Self.running(["my-tool"], focus: .files).row(for: zsh))
        #expect(unknown.menuProgramIcon == nil && unknown.menuSymbol == "apple.terminal")
        #expect(unknown.menuAccessibilityLabel == "zsh, running my-tool")
        for p in [Self.running(nil, focus: .files), Self.running(["nvim"], state: .exited, focus: .files)] {
            let row = try #require(p.row(for: zsh))
            #expect(row.programIcon == nil && row.menuAccessibilityLabel == nil)
        }
        #expect(Self.running(["nvim"], focus: .files).row(for: .files)?.menuAccessibilityLabel == nil)
    }

    /// Only the agents on screen are read: the one pane's, or both halves' of a split.
    @Test func onlyTheAgentsOnScreenAreShown() {
        let both = [Self.core, Self.second].map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) }
        let layout = SessionLayout(main: [.agent(Self.core), .agent(Self.second), .files])
        #expect(Self.agents(both, layout: layout).shownAgents == [Self.core])
        #expect(Self.agents(both, layout: layout, focus: .agent(Self.second)).shownAgents == [Self.second])
        #expect(Self.agents(both, layout: layout, focus: .files).shownAgents.isEmpty)
        let split = SessionSplit(isShown: true, left: .agent(Self.core), right: .agent(Self.second))
        #expect(Self.agents(both, layout: layout, split: split, width: Self.wide).shownAgents == [Self.core, Self.second])
    }

    /// #893: a retired Home tab from an older layout is listed and closes like any other.
    @Test func aRetiredHomeTabIsOrdinary() {
        let home = Surface.unknown(kind: "home", id: nil)
        let p = Self.presentation(SessionLayout(main: [home, .agent(Self.core)]))
        #expect(p.rows.map(\.surface) == [home, .agent(Self.core)])
    }

    // MARK: Front tab with notes (#1647, #1648)

    @Test func addNotesActsOnTheTabInFront() {
        let a = BrowserTabID(host: Self.host, local: "a"), b = BrowserTabID(host: Self.host, local: "b")
        let layout = SessionLayout(main: [.agent(Self.core), .browser(a)], side: [.browser(b)], sideCollapsed: false)
        #expect(Self.presentation(layout, selection: SurfaceSelection(main: .agent(Self.core)), focus: .agent(Self.core)).frontNoted(simulators: true) == nil)
        #expect(Self.presentation(layout, selection: SurfaceSelection(main: .browser(a)), focus: .browser(a)).frontNoted(simulators: true) == .browser(a))

        let both = SessionSplit(left: .browser(a), right: .browser(b))
        #expect(Self.presentation(layout, focus: .browser(b), split: both, width: Self.wide).frontNoted(simulators: true) == .browser(b))
        let one = SessionSplit(left: .agent(Self.core), right: .browser(b))
        #expect(Self.presentation(layout, focus: .agent(Self.core), split: one, width: Self.wide).frontNoted(simulators: true) == .browser(b), "the only one on screen")

        let device = SimulatorTabID(host: Self.host, local: "d")
        let mixed = SessionLayout(main: [.simulator(device)], side: [.browser(b)], sideCollapsed: false)
        let pair = SessionSplit(left: .simulator(device), right: .browser(b))
        #expect(Self.presentation(mixed, focus: .simulator(device), split: pair, width: Self.wide).frontNoted(simulators: true) == .simulator(device))
        #expect(Self.presentation(mixed, selection: SurfaceSelection(main: .simulator(device))).frontNoted(simulators: true) == .simulator(device))
        #expect(Self.presentation(mixed, split: pair, width: Self.wide).frontNoted(simulators: true) == .browser(b), "none focused")
        // An older host: only the page can be noted.
        #expect(Self.presentation(mixed, focus: .simulator(device), split: pair, width: Self.wide).frontNoted(simulators: false) == .browser(b))
        #expect(Self.presentation(mixed, selection: SurfaceSelection(main: .simulator(device))).frontNoted(simulators: false) == nil)
    }
}
