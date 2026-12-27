import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The row's accessibility leaf: the one element (`SidebarRowLeaf`) that carries the row's id, value and combined
/// label is the same whether Allow / Deny or `+` are shown (they are siblings of it, never inside it), so its type and
/// id never flip. In process SwiftUI builds no accessibility tree (no client asks), so the structure seen by
/// XCUITest is checked by the Mac UI tests; this checks what the leaf carries.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SidebarRowsAccessibilityTests {
    private let approval = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash")
    private let started = Date(timeIntervalSinceReferenceDate: 1_000)
    private let badge = ProviderBadge.Label(
        provider: ProviderID("codex"), name: "Codex", icon: ProviderIcon(assetName: "codex", symbol: "c.square.fill")
    )

    private func content(pending: PendingRequestSummary? = nil) -> SidebarRowContent {
        SidebarRowContent(
            name: "fix-login", glyph: pending == nil ? .working : .waitingApproval, runningTasks: 2,
            turnStartedAt: started, pending: pending, git: GitSummary(branch: "feat/login", additions: 3, deletions: 1)
        )
    }

    private func label(_ leaf: SidebarRowLeaf) -> String {
        SidebarRowText.accessibilityLabel(leaf.content, provider: leaf.provider, now: started.addingTimeInterval(5))
    }

    @Test(arguments: [false, true])
    func aSessionRowsLeafCarriesItsIdAndLabelWithOrWithoutButtons(withButtons: Bool) {
        let row = SidebarSessionRowView(
            content: content(pending: withButtons ? approval : nil), providerBadge: badge,
            rowID: "session-row-fix-login", respond: { _ in }
        )
        #expect(row.leaf.identifier == "session-row-fix-login")
        let text = label(row.leaf)
        #expect(text.contains("2 running tasks"), "\(text)")
        #expect(text.contains("Provider: Codex"), "\(text)")
        #expect(text.contains("Bash") == withButtons, "\(text)")
        // A responder (the buttons) changes nothing on the leaf.
        let noButtons = SidebarSessionRowView(
            content: content(pending: withButtons ? approval : nil), providerBadge: badge,
            rowID: "session-row-fix-login"
        )
        #expect(row.leaf == noButtons.leaf)
    }

    @Test(arguments: [false, true])
    func aHeadersLeafIsTheSameHoveredOrNot(hovering: Bool) {
        func header(hovering: Bool) -> SidebarProjectHeaderView {
            SidebarProjectHeaderView(
                projectName: "percolator", icon: .default, tint: "#1C7ED6", selected: false, hovering: hovering, onNewSession: {}
            )
        }
        let leaf = header(hovering: hovering).leaf
        #expect(leaf.identifier == "project-header-percolator")
        #expect(leaf.value == "#1C7ED6")
        #expect(leaf.provider == nil)
        #expect(label(leaf) == "percolator")
        #expect(leaf == header(hovering: !hovering).leaf, "`+` and the chevron never change the leaf")
    }

    @Test func anUntintedHeadersValueIsDefault() {
        let header = SidebarProjectHeaderView(projectName: "p", icon: .default, tint: nil, selected: false, hovering: false, onNewSession: nil)
        #expect(header.leaf.value == "default")
    }

    /// #894: a collapsed header says what its count and dot mean in the tooltip and label; an expanded one says nothing more.
    @Test func aCollapsedHeadersLeafCarriesTheRollupWording() {
        let rollup = SidebarModel.Rollup(count: 7, needYou: 2, worst: .needsApproval)
        func header(collapsed: Bool) -> SidebarProjectHeaderView {
            SidebarProjectHeaderView(
                projectName: "percolator", icon: .default, tint: nil, rollup: rollup, collapsed: collapsed, selected: false,
                hovering: false, onNewSession: nil
            )
        }
        #expect(header(collapsed: true).leaf.note == "7 · 2 need you")
        #expect(header(collapsed: false).leaf.note == nil)
    }

    /// #1635: the project's line says what its workspace does, and nothing at rest.
    @Test func aHeadersLeafSaysItsWorkspacesState() {
        func header(_ workspace: SidebarRowContent?, collapsed: Bool = false) -> SidebarProjectHeaderView {
            SidebarProjectHeaderView(
                projectName: "percolator", icon: .default, tint: nil, workspace: workspace,
                rollup: SidebarModel.Rollup(count: 7, needYou: 2, worst: .needsApproval), collapsed: collapsed, selected: false,
                hovering: false, onNewSession: nil
            )
        }
        var waiting = content(pending: approval)
        waiting.sharedWorkspace = true
        let text = label(header(waiting).leaf)
        #expect(header(waiting).workspaceGlyph == .waitingApproval)
        #expect(text.hasPrefix("percolator") && text.contains("Bash") && !text.contains("fix-login"), "\(text)")
        #expect(!text.contains("uses this folder") && !text.contains("feat/login"), "\(text)")
        #expect(header(waiting, collapsed: true).leaf.note == "7 · 2 need you", "the count stays")
        let resting = SidebarRowContent(name: "percolator", glyph: .idle)
        #expect(header(resting).workspaceGlyph == nil && header(resting).leaf == header(nil).leaf)
        // Its builds and its landing count as a state, as in a session's row.
        var building = resting
        building.slot = SlotStatus(job: SlotJob(
            id: "xcode:1", pool: "xcode", weight: 1, state: .running, position: nil, project: "p", worktree: "/w/a",
            sessionID: SlotPresentationTests.mine, label: "swift test", command: "swift", enqueuedAt: started, admittedAt: started
        ), phase: .running(since: started))
        #expect(header(building).workspaceGlyph == .building)
    }

    @Test(arguments: [false, true])
    func anAccountWorthNamingJoinsTheRowsLabel(needsAttention: Bool) {
        var content = content()
        content.account = SidebarAccountBadge(label: "Work", needsAttention: needsAttention, providerName: "Claude")
        let row = SidebarSessionRowView(content: content, rowID: "session-row-fix-login")
        let text = label(row.leaf)
        #expect(text.contains(needsAttention ? "Account: Work, needs attention" : "Account: Work"), "\(text)")
        #expect(text.contains("needs attention") == needsAttention, "\(text)")
        let help = SidebarRowText.help(content, now: started.addingTimeInterval(5))
        #expect(help?.contains(needsAttention ? "Account: Work, needs attention" : "Account: Work") == true, "\(String(describing: help))")
        #expect(!label(SidebarSessionRowView(content: self.content()).leaf).contains("Account:"))
    }

    /// #233: a title typing in draws its prefix; the row's label keeps the whole name (VoiceOver never reads "F", "Fi").
    @Test func aTypingTitleKeepsTheWholeNameInTheLabel() {
        let row = SidebarSessionRowView(content: content(), title: "fi", rowID: "session-row-fix-login")
        #expect(label(row.leaf).hasPrefix("fix-login"), "\(label(row.leaf))")
    }

    /// #894: rows are one line, so the shared-folder marker, provider and branch are in the label and the tooltip.
    @Test func theSharedFolderMarkerJoinsTheLabelAndTheTooltip() {
        var shared = SidebarRowContent(name: "fix-login", glyph: .idle)
        #expect(!label(SidebarSessionRowView(content: shared).leaf).contains("uses this folder"))
        #expect(SidebarRowText.help(shared, now: started) == nil)
        shared.sharedWorkspace = true
        let text = label(SidebarSessionRowView(content: shared, rowID: "session-row-fix-login").leaf)
        #expect(text.contains("Another session uses this folder"), "\(text)")
        #expect(SidebarRowText.help(shared, now: started) == "Another session uses this folder")
    }

    @Test func providerAndBranchAreInTheTooltip() {
        let help = SidebarRowText.help(content(), provider: "Codex", now: started.addingTimeInterval(5))
        #expect(help?.contains("Provider: Codex") == true && help?.contains("Branch feat/login") == true, "\(String(describing: help))")
    }

    /// #698: the summary is in the tooltip and the label, after the state; no wording in the row itself.
    @Test(arguments: [
        (SidebarModel.GlyphState.done, "Done"), (.blocked, "Blocked"), (.failed, "Failed"),
    ])
    func aReportedOutcomeNamesItsStateAndSummaryInTheTooltipAndLabel(glyph: SidebarModel.GlyphState, state: String) {
        var reported = SidebarRowContent(name: "fix-login", glyph: glyph)
        reported.outcomeSummary = "needs the API key"
        #expect(SidebarRowText.help(reported, now: started) == "\(state)\nneeds the API key")
        let text = label(SidebarSessionRowView(content: reported, rowID: "session-row-fix-login").leaf)
        #expect(text.hasPrefix("fix-login, \(state), needs the API key"), "\(text)")
    }

    @Test func aRowWithoutAReportSaysNothingOfIt() {
        let plain = SidebarRowContent(name: "fix-login", glyph: .done)
        #expect(SidebarRowText.help(plain, now: started) == "Done")
    }
}
