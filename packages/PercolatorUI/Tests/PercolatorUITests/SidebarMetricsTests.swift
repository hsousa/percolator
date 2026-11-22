import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SidebarMetricsTests {
    @Test func theTileIs26AndBothGapsAre10() {
        #expect(SidebarMetrics.tile == 26)
        #expect(SidebarMetrics.headerHorizontalPadding == Spacing.s)
        #expect(SidebarMetrics.nameGap == 10)
    }

    /// #894 full tree: a session's glyph starts `sessionGlyphIndent` right of the tile's leading edge, its title one
    /// `nameGap` after the glyph: the glyph → title gap is the tile → name gap.
    @Test(arguments: [SidebarMetrics.memberProjectLeading, SidebarMetrics.topLevelProjectLeading])
    func glyphToTitleGapEqualsTileToNameGap(projectLeading: CGFloat) {
        let inset = SidebarMetrics.sessionTextInset(projectLeading: projectLeading)
        let glyphLeading = SidebarMetrics.gutterCentre(textInset: inset) - SidebarMetrics.glyph / 2
        #expect(glyphLeading == projectLeading + SidebarMetrics.sessionGlyphIndent)
        #expect(inset - (glyphLeading + SidebarMetrics.glyph) == SidebarMetrics.nameGap)
        #expect(SidebarMetrics.sessionTextInset == SidebarMetrics.sessionTextInset(projectLeading: SidebarMetrics.headerHorizontalPadding))
    }

    /// The trunk leaves the tile at its centre; each elbow runs from there to the glyph's leading edge, with room for a
    /// rounded corner.
    @Test(arguments: [SidebarMetrics.memberProjectLeading, SidebarMetrics.topLevelProjectLeading])
    func treeElbowsReachTheGlyphFromTheTrunk(projectLeading: CGFloat) {
        let trunk = SidebarMetrics.trunkX(projectLeading: projectLeading)
        #expect(trunk == projectLeading + SidebarMetrics.tile / 2)
        let run = projectLeading + SidebarMetrics.sessionGlyphIndent - trunk
        #expect(run > SidebarMetrics.treeElbowRadius)
        #expect(SidebarMetrics.treeLineWidth > 0)
    }

    // MARK: Elapsed

    @Test func elapsedIsCompact() {
        #expect(SidebarRowText.elapsed(0) == "0s")
        #expect(SidebarRowText.elapsed(28) == "28s")
        #expect(SidebarRowText.elapsed(59.9) == "59s")
        #expect(SidebarRowText.elapsed(60) == "1m")
        #expect(SidebarRowText.elapsed(4 * 60 + 59) == "4m")
        #expect(SidebarRowText.elapsed(3600) == "1h")
        #expect(SidebarRowText.elapsed(3600 + 5 * 60 + 12) == "1h 5m")
        #expect(SidebarRowText.elapsed(-5) == "0s", "a clock behind the daemon's never shows a negative time")
    }

    // MARK: Help and accessibility

    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func content(
        glyph: SidebarModel.GlyphState = .working, started: TimeInterval? = 28, tasks: Int = 0,
        pending: PendingRequestSummary? = nil, git: GitSummary? = nil, kind: SidebarModel.Kind? = nil
    ) -> SidebarRowContent {
        SidebarRowContent(
            name: "fix-login", glyph: glyph, runningTasks: tasks,
            turnStartedAt: started.map { now.addingTimeInterval(-$0) }, pending: pending, git: git, kind: kind
        )
    }

    @Test func helpSaysTheStateAndElapsedTime() {
        #expect(SidebarRowText.help(content(), now: now) == "Working 28s")
        #expect(SidebarRowText.help(content(started: 4 * 60 + 2), now: now) == "Working 4m")
        #expect(SidebarRowText.help(content(glyph: .stopped, started: nil), now: now) == "Stopped")
        #expect(SidebarRowText.help(content(glyph: .idle, started: nil), now: now) == nil)
    }

    @Test func accessibilityLabelCombinesEverythingButGitChanges() {
        let label = SidebarRowText.accessibilityLabel(
            content(
                tasks: 2, git: GitSummary(branch: "feat/login", additions: 12, deletions: 3, ahead: 1, behind: 2), kind: .worktree
            ),
            provider: "Codex", now: now
        )
        #expect(label.contains("fix-login"), "\(label)")
        #expect(label.contains("Working"), "\(label)")
        #expect(label.contains("28s"), "\(label)")
        #expect(label.contains("2 running tasks"), "\(label)")
        #expect(label.contains("Provider: Codex"), "\(label)")
        #expect(label.contains("Worktree"), "\(label)")
        #expect(label.contains("Branch feat/login"), "\(label)")
        // #589: changes, ahead/behind and clean left the sidebar row (#408 gives them a home).
        for gone in ["ahead", "behind", "added", "removed", "files changed", "No changes"] {
            #expect(!label.contains(gone), "\(gone): \(label)")
        }
    }

    @Test func accessibilityLabelSaysOneTaskAndLeavesOutWhatIsAbsent() {
        let label = SidebarRowText.accessibilityLabel(
            content(glyph: .unread, started: nil, tasks: 1, git: GitSummary(branch: "main", dirtyFiles: 3), kind: .root),
            provider: nil, now: now
        )
        #expect(label.contains("1 running task"), "\(label)")
        #expect(!label.contains("tasks"), "\(label)")
        #expect(label.contains("Unread"), "\(label)")
        #expect(label.contains("Project root"), "\(label)")
        #expect(!label.contains("files changed") && !label.contains("No changes"), "\(label)")
        #expect(!label.contains("Provider:"), "\(label)")
        let bare = SidebarRowText.accessibilityLabel(content(glyph: .idle, started: nil), provider: nil, now: now)
        #expect(bare == "fix-login", "no kind (a project header's home): no workspace words: \(bare)")
    }

    @Test func helpNamesRunningTasksAfterTheStateAndSlot() {
        #expect(SidebarRowText.help(content(tasks: 2), now: now) == "Working 28s\n2 running tasks")
        #expect(SidebarRowText.help(content(glyph: .idle, started: nil, tasks: 1), now: now) == "1 running task")
        #expect(SidebarRowText.help(content(glyph: .idle, started: nil, tasks: 0), now: now) == nil)
    }

    /// The gutter shows the kind only while idle, so the tooltip always names it, last.
    @Test func helpEndsWithWhereTheSessionRuns() {
        #expect(SidebarRowText.help(content(glyph: .idle, started: nil, kind: .worktree), now: now) == "Worktree")
        #expect(SidebarRowText.help(content(tasks: 1, kind: .root), now: now) == "Working 28s\n1 running task\nProject root")
    }

    @Test func aPendingApprovalNamesTheToolAndTheOthersWaiting() {
        let pending = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash", count: 3)
        let label = SidebarRowText.accessibilityLabel(
            content(glyph: .waitingApproval, started: 10, pending: pending), provider: nil, now: now
        )
        #expect(label.contains("Bash"), "\(label)")
        #expect(label.contains("2 more"), "\(label)")
        #expect(SidebarRowText.approvalTool(pending) == "Bash")
        #expect(SidebarRowText.approvalTool(PendingRequestSummary(requestID: "q", kind: .question, tool: "Ask")) == nil)
    }

    // MARK: Subtitle

    @Test func theSubtitleShowsTheBranchOnly() {
        #expect(SidebarRowText.branch(GitSummary(branch: "b", additions: 4, deletions: 2, ahead: 1, behind: 3), fallbackBranch: nil) == "b")
        #expect(SidebarRowText.branch(GitSummary(branch: nil), fallbackBranch: "created-as") == "created-as")
        #expect(SidebarRowText.branch(nil, fallbackBranch: "wt") == "wt")
        #expect(SidebarRowText.branch(nil, fallbackBranch: nil) == nil)
    }

    @Test func workspaceWordsNameRootAndWorktree() {
        #expect(SidebarRowText.workspaceWords(.root) == "Project root")
        #expect(SidebarRowText.workspaceWords(.worktree) == "Worktree")
        #expect(SidebarRowText.workspaceWords(nil) == nil)
    }
}
