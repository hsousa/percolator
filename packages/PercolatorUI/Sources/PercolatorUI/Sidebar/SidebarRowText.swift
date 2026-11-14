import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a sidebar row (a session, or a project header that is its home) shows: the `SidebarModel.Row` fields the views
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
    /// Where the session runs (project root or a worktree); nil for a project header's home, which is always the root.
    public var kind: SidebarModel.Kind?

    public init(
        name: String, glyph: SidebarModel.GlyphState, runningTasks: Int = 0, turnStartedAt: Date? = nil,
        pending: PendingRequestSummary? = nil, git: GitSummary? = nil, hasAgent: Bool = true,
        fallbackBranch: String? = nil, account: SidebarAccountBadge? = nil,
        sharedWorkspace: Bool = false, slot: SlotStatus? = nil, kind: SidebarModel.Kind? = nil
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
    }

    public init(
        row: SidebarModel.Row, fallbackBranch: String? = nil, account: SidebarAccountBadge? = nil, slot: SlotStatus? = nil
    ) {
        self.init(
            name: row.name, glyph: row.glyph, runningTasks: row.runningTasks, turnStartedAt: row.turnStartedAt,
            pending: row.pending, git: row.git, hasAgent: row.hasAgent,
            fallbackBranch: fallbackBranch, account: account, sharedWorkspace: row.sharedWorkspace, slot: slot,
            kind: row.kind
        )
    }

    /// Same rule as `SidebarModel.Row.isAlive`: a home that is alive gets the full two-line header.
    public var isAlive: Bool { hasAgent && glyph != .missing }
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

/// The words of a sidebar row: its subtitle's git part, its tooltip and its accessibility label. Pure, so the wording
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

    private static func stateWords(_ glyph: SidebarModel.GlyphState) -> String? {
        glyph == .idle ? nil : String(localized: StatusGlyphStyle(state: glyph).label)
    }

    /// Only a working turn shows its elapsed time: it is the only state that re-reads it (`ElapsedSchedule.ticks`), so a
    /// waiting row's time would freeze where it was computed.
    private static func elapsedText(_ content: SidebarRowContent, now: Date) -> String? {
        guard ElapsedSchedule.ticks(content), let start = content.turnStartedAt else { return nil }
        return elapsed(now.timeIntervalSince(start))
    }

    /// The tooltip: the state, with a working turn's elapsed time ("Working 28s"), then the queue slot's full text and the
    /// running tasks ("2 running tasks"), then where the session runs ("Worktree": the gutter shows it only while idle),
    /// each on its own line (the row shows their icons only); nil when there is none.
    static func help(_ content: SidebarRowContent, now: Date) -> String? {
        var lines: [String] = []
        if let state = stateWords(content.glyph) {
            if let elapsed = elapsedText(content, now: now) {
                lines.append(String(localized: "\(state) \(elapsed)", bundle: #bundle))
            } else {
                lines.append(state)
            }
        }
        if let slot = content.slot { lines.append(SlotChipPresentation(status: slot, now: now).label) }
        if let tasks = RunningTasksPresentation(count: content.runningTasks) { lines.append(tasks.label) }
        if let words = workspaceWords(content.kind) { lines.append(words) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// "Account: <label>", with ", needs attention" when it does.
    static func accountLabel(_ account: SidebarAccountBadge) -> String {
        account.needsAttention
            ? String(localized: "Account: \(account.label), needs attention", bundle: #bundle)
            : String(localized: "Account: \(account.label)", bundle: #bundle)
    }

    /// The account's tooltip in the subtitle.
    static func accountHelp(_ account: SidebarAccountBadge) -> String {
        account.needsAttention
            ? String(localized: "This account needs attention: sign in again or pick another", bundle: #bundle)
            : String(localized: "\(account.providerName) account: \(account.label)", bundle: #bundle)
    }

    /// The tooltip and accessibility phrase of the shared-folder marker.
    static var sharedFolderText: String { String(localized: "Another session uses this folder", bundle: #bundle) }

    /// Whether the row has a subtitle line: branch, provider mark, account or shared-folder marker.
    static func showsSubtitle(_ content: SidebarRowContent, provider: ProviderBadge.Label?, showsDetails: Bool) -> Bool {
        guard showsDetails else { return false }
        return content.branch != nil || provider != nil
            || content.account != nil || content.sharedWorkspace
    }

    /// Name, state, elapsed time, pending tool, the queue slot's full text, "N running task(s)", "Provider: <name>", "Account:
    /// <label>", "Another session uses this folder", "Project root"/"Worktree", branch. No change summary (#589).
    static func accessibilityLabel(_ content: SidebarRowContent, provider: String?, now: Date) -> String {
        var parts = [content.name]
        if let state = stateWords(content.glyph) { parts.append(state) }
        if let elapsed = elapsedText(content, now: now) { parts.append(elapsed) }
        if let tool = approvalTool(content.pending) {
            parts.append(tool)
            if let pending = content.pending, pending.count > 1 {
                parts.append(String(localized: "\(pending.count - 1) more waiting", bundle: #bundle))
            }
        }
        if let slot = content.slot { parts.append(SlotChipPresentation(status: slot, now: now).label) }
        if let tasks = RunningTasksPresentation(count: content.runningTasks) { parts.append(tasks.label) }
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
