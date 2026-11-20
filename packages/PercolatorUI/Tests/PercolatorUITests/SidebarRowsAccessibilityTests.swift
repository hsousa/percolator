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

    @Test(arguments: [false, true], [false, true])
    func aHeadersLeafIsTheSameHoveredOrNotWithOrWithoutButtons(hovering: Bool, withButtons: Bool) {
        func header(hovering: Bool, respond: ((PermissionDecision) -> Void)?) -> SidebarProjectHeaderView {
            SidebarProjectHeaderView(
                projectName: "percolator", icon: .default, tint: nil, home: content(pending: withButtons ? approval : nil),
                providerBadge: badge, selected: false, hovering: hovering, onNewSession: {}, respond: respond
            )
        }
        let leaf = header(hovering: hovering, respond: { _ in }).leaf
        #expect(leaf.identifier == "project-header-percolator")
        #expect(leaf.value == "default")
        let text = label(leaf)
        #expect(text.hasPrefix("percolator"), "\(text)")
        #expect(text.contains("2 running tasks"), "\(text)")
        #expect(text.contains("Provider: Codex"), "\(text)")
        #expect(leaf == header(hovering: !hovering, respond: nil).leaf, "`+` and the buttons never change the leaf")
    }

    @Test func aTintedMinimalHeadersLeafCarriesItsTintAndNoProvider() {
        let header = SidebarProjectHeaderView(
            projectName: "percolator", icon: .default, tint: "#1C7ED6", home: nil, providerBadge: badge, selected: false,
            hovering: true, onNewSession: {}
        )
        #expect(header.leaf.identifier == "project-header-percolator")
        #expect(header.leaf.value == "#1C7ED6")
        #expect(header.leaf.provider == nil)
        #expect(label(header.leaf) == "percolator")
    }

    @Test(arguments: [false, true])
    func anAccountWorthNamingJoinsTheRowsLabel(needsAttention: Bool) {
        var content = content()
        content.account = SidebarAccountBadge(label: "Work", needsAttention: needsAttention, providerName: "Claude")
        let row = SidebarSessionRowView(content: content, rowID: "session-row-fix-login")
        let text = label(row.leaf)
        #expect(text.contains(needsAttention ? "Account: Work, needs attention" : "Account: Work"), "\(text)")
        #expect(text.contains("needs attention") == needsAttention, "\(text)")
        #expect(
            SidebarRowText.accountHelp(content.account!)
                == (needsAttention ? "This account needs attention: sign in again or pick another" : "Claude account: Work")
        )
        #expect(!label(SidebarSessionRowView(content: self.content()).leaf).contains("Account:"))
    }

    /// #233: a title typing in draws its prefix; the row's label keeps the whole name (VoiceOver never reads "F", "Fi").
    @Test func aTypingTitleKeepsTheWholeNameInTheLabel() {
        let row = SidebarSessionRowView(content: content(), title: "fi", rowID: "session-row-fix-login")
        #expect(label(row.leaf).hasPrefix("fix-login"), "\(label(row.leaf))")
    }

    @Test func theSharedFolderMarkerShowsInTheSubtitleAndJoinsTheLabel() {
        var shared = SidebarRowContent(name: "fix-login", glyph: .idle)
        #expect(!SidebarRowText.showsSubtitle(shared, provider: nil, showsDetails: true))
        #expect(!label(SidebarSessionRowView(content: shared).leaf).contains("uses this folder"))
        shared.sharedWorkspace = true
        #expect(SidebarRowText.showsSubtitle(shared, provider: nil, showsDetails: true), "the marker alone makes a subtitle")
        #expect(!SidebarRowText.showsSubtitle(shared, provider: nil, showsDetails: false), "a minimal header has none")
        let text = label(SidebarSessionRowView(content: shared, rowID: "session-row-fix-login").leaf)
        #expect(text.contains("Another session uses this folder"), "\(text)")
    }
}
