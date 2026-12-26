import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a sidebar row (a session) shows: the `SidebarModel.Row` fields the views
/// read, so they never reach into `DaemonStore` and tests build one directly.
public struct SidebarRowContent: Equatable, Sendable {
    public var name: String
    public var glyph: SidebarModel.GlyphState
    public var runningTasks: Int
    public var turnStartedAt: Date?
    public var pending: PendingRequestSummary?
    public var hasAgent: Bool
    /// The live branch, else the one the session was created on (`fallbackBranch`, `Workspace.worktree.branch`). Only
    /// the branch, not the whole git summary: a change count changing must not re-render the row (#589).
    public var branch: String?
    /// The session's account, only when it is worth naming (not the default, or it needs attention).
    public var account: SidebarAccountBadge?
    /// Another session uses this session's folder (`SidebarModel.Row.sharedWorkspace`).
    public var sharedWorkspace: Bool
    /// The session's place in the machine-wide build/test queue (#192); nil when it has no job there.
    public var slot: SlotStatus?
    /// Where the session runs (project root or a worktree).
    public var kind: SidebarModel.Kind?
    /// The one-line summary the session's agent reported (#698), shown in the tooltip and label after the state.
    public var outcomeSummary: String?
    /// The nested children's rollup (#704); nil without children. Its wording shows in the tooltip and label only while
    /// the children are collapsed.
    public var childrenRollup: SidebarModel.Rollup?
    public var childrenCollapsed: Bool
    /// The parent when it lives in another project: the row is top-level here with a ↗ marker that opens it.
    public var crossProjectParent: SidebarModel.CrossProjectParent?
    /// The sessions this session's agent planned to start (#1069); its line is in the tooltip.
    public var plan: SpawnPlan?
    /// The session's work in the merge queue (#1592); nil when it has none there.
    public var landing: SessionLanding?

    /// The leading glyph as drawn. Work in the merge queue (#1592) shows on a row with no news, nobody waited for and no
    /// running turn, ahead of its builds; also over `done`, which then means landed. Else (#924) the row's `glyph`, except that build activity shows on a row with no news and no
    /// running turn (idle or background-only): its running job as `building`, its waiting one as `queued`, both above
    /// background work. News, a working turn and every other state keep their glyph; the slot's detail stays in the
    /// tooltip and label.
    public var displayGlyph: SidebarModel.GlyphState {
        if let landing, glyph == .idle || glyph == .background || glyph == .done { return landing.glyph }
        guard glyph == .idle || glyph == .background, let slot else { return glyph }
        if case .running = slot.phase { return .building }
        return .queued
    }

    public init(
        name: String, glyph: SidebarModel.GlyphState, runningTasks: Int = 0, turnStartedAt: Date? = nil,
        pending: PendingRequestSummary? = nil, git: GitSummary? = nil, hasAgent: Bool = true,
        fallbackBranch: String? = nil, account: SidebarAccountBadge? = nil,
        sharedWorkspace: Bool = false, slot: SlotStatus? = nil, kind: SidebarModel.Kind? = nil, outcomeSummary: String? = nil,
        childrenRollup: SidebarModel.Rollup? = nil, childrenCollapsed: Bool = false,
        crossProjectParent: SidebarModel.CrossProjectParent? = nil, plan: SpawnPlan? = nil, landing: SessionLanding? = nil
    ) {
        self.name = name
        self.glyph = glyph
        self.runningTasks = runningTasks
        self.turnStartedAt = turnStartedAt
        self.pending = pending
        self.hasAgent = hasAgent
        self.branch = SidebarRowText.branch(git, fallbackBranch: fallbackBranch)
        self.account = account
        self.sharedWorkspace = sharedWorkspace
        self.slot = slot
        self.kind = kind
        self.outcomeSummary = outcomeSummary
        self.childrenRollup = childrenRollup
        self.childrenCollapsed = childrenCollapsed
        self.crossProjectParent = crossProjectParent
        self.plan = plan
        self.landing = landing
    }

    public init(
        row: SidebarModel.Row, fallbackBranch: String? = nil, account: SidebarAccountBadge? = nil, slot: SlotStatus? = nil,
        landing: SessionLanding? = nil
    ) {
        self.init(
            name: row.name, glyph: row.glyph, runningTasks: row.runningTasks, turnStartedAt: row.turnStartedAt,
            pending: row.pending, git: row.git, hasAgent: row.hasAgent,
            fallbackBranch: fallbackBranch, account: account, sharedWorkspace: row.sharedWorkspace, slot: slot,
            kind: row.kind, outcomeSummary: row.outcome.map(SidebarRowText.outcomeWords), childrenRollup: row.children,
            childrenCollapsed: row.childrenCollapsed, crossProjectParent: row.crossProjectParent, plan: row.plan, landing: landing
        )
    }

    /// The row has nested children (its disclosure shows).
    public var hasChildren: Bool { childrenRollup != nil }
}

/// A session's account in its row's subtitle: the account's label, whether it needs attention (signed out, or the
/// account is gone), and its provider's name (said in the tooltip).
public struct SidebarAccountBadge: Equatable, Sendable {
    public var label: String
    public var needsAttention: Bool
    public var providerName: String

    public init(label: String, needsAttention: Bool, providerName: String) {
        self.label = label
        self.needsAttention = needsAttention
        self.providerName = providerName
    }
}

/// The words of a sidebar row: its tooltip and its accessibility label. Pure, so the wording
/// is tested; `now` is passed in (never the real clock).
enum SidebarRowText {
    /// The subtitle's branch: git's, else the one the session was made on. The row says nothing else about git (#589:
    /// changes, ahead/behind and `clean` left the sidebar).
    static func branch(_ git: GitSummary?, fallbackBranch: String?) -> String? {
        git?.branch ?? fallbackBranch
    }

    /// Where the session runs, in words (the tooltip's last line and part of the row's label); nil without a kind.
    static func workspaceWords(_ kind: SidebarModel.Kind?) -> String? {
        kind.map { String(localized: StatusGlyphStyle(state: .idle, kind: $0).label) }
    }

    /// An outcome's words in the tooltip and label: the agent's summary, or for one the daemon inferred from the checkout
    /// (#1366) its summary marked as inferred, never as the agent's claim.
    static func outcomeWords(_ outcome: SessionOutcome) -> String {
        outcome.isInferred
            ? String(localized: "\(outcome.summary) (inferred: the agent didn't report)", bundle: #bundle)
            : outcome.summary
    }

    /// Compact elapsed time: "28s", "4m", "1h", "1h 5m". Never negative (a clock behind the daemon's shows 0s).
    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        if total < 60 { return String(localized: "\(total)s", bundle: #bundle) }
        let minutes = total / 60
        if minutes < 60 { return String(localized: "\(minutes)m", bundle: #bundle) }
        let (hours, rest) = (minutes / 60, minutes % 60)
        return rest == 0
            ? String(localized: "\(hours)h", bundle: #bundle)
            : String(localized: "\(hours)h \(rest)m", bundle: #bundle)
    }

    /// The tool a row's approval part names: only for an approval (a question shows its glyph alone).
    static func approvalTool(_ pending: PendingRequestSummary?) -> String? {
        guard let pending, pending.kind == .approval else { return nil }
        return pending.tool
    }

    private static func stateWords(_ content: SidebarRowContent) -> String? {
        // The merge queue's line says what is asked.
        if content.landing?.phase == .needsApproval, content.pending == nil, content.displayGlyph == .waitingApproval { return nil }
        let glyph = content.displayGlyph
        return switch glyph {
        case .idle, .building, .queued, .mergeQueued, .merging: nil  // the slot's and the merge queue's own lines name them
        default: String(localized: StatusGlyphStyle(state: glyph).label)
        }
    }

    /// Only a working turn shows its elapsed time: it is the only state that re-reads it (`ElapsedSchedule.ticks`), so a
    /// waiting row's time would freeze where it was computed.
    private static func elapsedText(_ content: SidebarRowContent, now: Date) -> String? {
        guard ElapsedSchedule.ticks(content), let start = content.turnStartedAt else { return nil }
        return elapsed(now.timeIntervalSince(start))
    }

    /// The tooltip: the state, with a working turn's elapsed time ("Working 28s"), then the queue slot's full text and the
    /// running tasks ("2 running tasks"), then what the one-line row no longer shows (#894): provider, account, where the
    /// session runs ("Worktree"), branch and the shared-folder marker, each on its own line; nil when there is none.
    static func help(_ content: SidebarRowContent, provider: String? = nil, now: Date) -> String? {
        var lines: [String] = []
        if let state = stateWords(content) {
            if let elapsed = elapsedText(content, now: now) {
                lines.append(String(localized: "\(state) \(elapsed)", bundle: #bundle))
            } else {
                lines.append(state)
            }
            if let summary = content.outcomeSummary { lines.append(summary) }
        }
        if let landing = content.landing { lines.append(MergeQueueWords.row(landing, now: now)) }
        if let slot = content.slot { lines.append(SlotChipPresentation(status: slot, now: now).label) }
        if let tasks = RunningTasksPresentation(count: content.runningTasks) { lines.append(tasks.label) }
        if let parent = content.crossProjectParent { lines.append(String(localized: "From \(parent.name)", bundle: #bundle)) }
        if let children = childrenWords(content) { lines.append(children) }
        if let plan = content.plan { lines.append(plan.menuLabel) }
        if let provider { lines.append(String(localized: "Provider: \(provider)", bundle: #bundle)) }
        if let account = content.account { lines.append(accountLabel(account)) }
        if let words = workspaceWords(content.kind) { lines.append(words) }
        if let branch = content.branch { lines.append(String(localized: "Branch \(branch)", bundle: #bundle)) }
        if content.sharedWorkspace { lines.append(sharedFolderText) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// The ↗ marker's label: what a click does.
    static func parentAction(_ parent: SidebarModel.CrossProjectParent) -> String {
        String(localized: "Go to “\(parent.name)”", bundle: #bundle)
    }

    /// The ↗ marker's tooltip: what a click does, then the parent's project, state and reported outcome.
    static func parentHelp(_ parent: SidebarModel.CrossProjectParent) -> String {
        var lines = [parentAction(parent), String(localized: "It started this session", bundle: #bundle)]
        if let project = parent.projectName { lines.append(String(localized: "Project: \(project)", bundle: #bundle)) }
        lines.append(String(localized: StatusGlyphStyle(state: parent.glyph).label))
        if parent.glyph != .idle, let outcome = parent.outcome { lines.append(outcomeWords(outcome)) }
        return lines.joined(separator: "\n")
    }

    /// "Children: 3 · 1 needs you" while the parent's children are collapsed: the full rollup the row's badge abbreviates.
    static func childrenWords(_ content: SidebarRowContent) -> String? {
        guard content.childrenCollapsed, let label = content.childrenRollup?.label else { return nil }
        return String(localized: "Children: \(label)", bundle: #bundle)
    }

    /// "Account: <label>", with ", needs attention" when it does.
    static func accountLabel(_ account: SidebarAccountBadge) -> String {
        account.needsAttention
            ? String(localized: "Account: \(account.label), needs attention", bundle: #bundle)
            : String(localized: "Account: \(account.label)", bundle: #bundle)
    }

    /// The tooltip and accessibility phrase of the shared-folder marker (#894: rows no longer draw it).
    static var sharedFolderText: String { String(localized: "Another session uses this folder", bundle: #bundle) }

    /// Name, state, elapsed time, pending tool, the queue slot's full text, "N running task(s)", "Provider: <name>", "Account:
    /// <label>", "Another session uses this folder", "Project root"/"Worktree", branch. No change summary (#589).
    static func accessibilityLabel(_ content: SidebarRowContent, provider: String?, now: Date) -> String {
        var parts = [content.name]
        if let state = stateWords(content) {
            parts.append(state)
            if let summary = content.outcomeSummary { parts.append(summary) }
        }
        if let elapsed = elapsedText(content, now: now) { parts.append(elapsed) }
        if let landing = content.landing { parts.append(MergeQueueWords.row(landing, now: now)) }
        if let tool = approvalTool(content.pending) {
            parts.append(tool)
            if let pending = content.pending, pending.count > 1 {
                parts.append(String(localized: "\(pending.count - 1) more waiting", bundle: #bundle))
            }
        }
        if let slot = content.slot { parts.append(SlotChipPresentation(status: slot, now: now).label) }
        if let tasks = RunningTasksPresentation(count: content.runningTasks) { parts.append(tasks.label) }
        if let parent = content.crossProjectParent { parts.append(String(localized: "from \(parent.name)", bundle: #bundle)) }
        if let children = childrenWords(content) { parts.append(children) }
        if let provider { parts.append(String(localized: "Provider: \(provider)", bundle: #bundle)) }
        if let account = content.account { parts.append(accountLabel(account)) }
        if content.sharedWorkspace { parts.append(sharedFolderText) }
        if let words = workspaceWords(content.kind) { parts.append(words) }
        if let branch = content.branch {
            parts.append(String(localized: "Branch \(branch)", bundle: #bundle))
        }
        return parts.joined(separator: ", ")
    }
}
