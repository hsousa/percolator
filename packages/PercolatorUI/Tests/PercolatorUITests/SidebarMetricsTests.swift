import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SidebarMetricsTests {
    @Test func sessionTextLinesUpWithTheProjectName() {
        #expect(SidebarMetrics.tile == 30)
        #expect(SidebarMetrics.headerHorizontalPadding == Spacing.s)
        #expect(SidebarMetrics.sessionTextInset == SidebarMetrics.headerHorizontalPadding + SidebarMetrics.tile + Spacing.m)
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
        pending: PendingRequestSummary? = nil, git: GitSummary? = nil
    ) -> SidebarRowContent {
        SidebarRowContent(
            name: "fix-login", glyph: glyph, runningTasks: tasks,
            turnStartedAt: started.map { now.addingTimeInterval(-$0) }, pending: pending, git: git
        )
    }

    @Test func helpSaysTheStateAndElapsedTime() {
        #expect(SidebarRowText.help(content(), now: now) == "Working 28s")
        #expect(SidebarRowText.help(content(started: 4 * 60 + 2), now: now) == "Working 4m")
        #expect(SidebarRowText.help(content(glyph: .stopped, started: nil), now: now) == "Stopped")
        #expect(SidebarRowText.help(content(glyph: .idle, started: nil), now: now) == nil)
    }

    @Test func accessibilityLabelCombinesEverything() {
        let label = SidebarRowText.accessibilityLabel(
            content(
                tasks: 2, git: GitSummary(branch: "feat/login", additions: 12, deletions: 3, ahead: 1, behind: 0)
            ),
            provider: "Codex", now: now
        )
        #expect(label.contains("fix-login"), "\(label)")
        #expect(label.contains("Working"), "\(label)")
        #expect(label.contains("28s"), "\(label)")
        #expect(label.contains("2 running tasks"), "\(label)")
        #expect(label.contains("Provider: Codex"), "\(label)")
        #expect(label.contains("feat/login"), "\(label)")
        #expect(label.contains("1 ahead"), "\(label)")
        #expect(!label.contains("behind"), "\(label)")
        #expect(label.contains("12 added"), "\(label)")
        #expect(label.contains("3 removed"), "\(label)")
    }

    @Test func accessibilityLabelSaysOneTaskAndCleanAndLeavesOutWhatIsAbsent() {
        let label = SidebarRowText.accessibilityLabel(
            content(glyph: .unread, started: nil, tasks: 1, git: GitSummary(branch: "main")), provider: nil, now: now
        )
        #expect(label.contains("1 running task"), "\(label)")
        #expect(!label.contains("tasks"), "\(label)")
        #expect(label.contains("Unread"), "\(label)")
        #expect(label.contains("No changes"), "\(label)")
        #expect(!label.contains("Provider:"), "\(label)")
        let bare = SidebarRowText.accessibilityLabel(content(glyph: .idle, started: nil), provider: nil, now: now)
        #expect(bare == "fix-login", "\(bare)")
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

    // MARK: Git subtitle

    @Test func gitPartShowsAheadBehindAndStatOrClean() {
        let dirty = SidebarRowText.git(GitSummary(branch: "b", additions: 4, deletions: 2, ahead: 1, behind: 3), fallbackBranch: nil)
        #expect(dirty == SidebarRowText.Git(branch: "b", ahead: "↑1", behind: "↓3", added: "+4", removed: "−2", isClean: false))
        let clean = SidebarRowText.git(GitSummary(branch: nil), fallbackBranch: "created-as")
        #expect(clean == SidebarRowText.Git(branch: "created-as", ahead: nil, behind: nil, added: nil, removed: nil, isClean: true))
        let onlyAdded = SidebarRowText.git(GitSummary(branch: "b", additions: 1), fallbackBranch: nil)
        #expect(onlyAdded?.added == "+1" && onlyAdded?.removed == "−0" && onlyAdded?.isClean == false)
        #expect(SidebarRowText.git(nil, fallbackBranch: nil) == nil)
        #expect(SidebarRowText.git(nil, fallbackBranch: "wt")?.branch == "wt")
        #expect(SidebarRowText.git(nil, fallbackBranch: "wt")?.isClean == false, "no summary: no stat claimed")
    }
}
