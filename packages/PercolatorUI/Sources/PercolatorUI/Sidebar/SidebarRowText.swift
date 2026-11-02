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
    public var git: GitSummary?
    public var hasAgent: Bool
    /// The branch the session was created on (`Workspace.worktree.branch`), shown while there is no live git summary.
    public var fallbackBranch: String?
    /// The session's account, only when it is worth naming (not the default, or it needs attention).
    public var account: SidebarAccountBadge?
    /// Another session uses this session's folder (`SidebarModel.Row.sharedWorkspace`).
    public var sharedWorkspace: Bool
    /// The session's place in the machine-wide build/test queue (#192); nil when it has no job there.
    public var slot: SlotStatus?

    public init(
        name: String, glyph: SidebarModel.GlyphState, runningTasks: Int = 0, turnStartedAt: Date? = nil,
        pending: PendingRequestSummary? = nil, git: GitSummary? = nil, hasAgent: Bool = true,
        fallbackBranch: String? = nil, account: SidebarAccountBadge? = nil,
        sharedWorkspace: Bool = false, slot: SlotStatus? = nil
    ) {
        self.name = name
        self.glyph = glyph
        self.runningTasks = runningTasks
        self.turnStartedAt = turnStartedAt
        self.pending = pending
        self.git = git
        self.hasAgent = hasAgent
        self.fallbackBranch = fallbackBranch
        self.account = account
        self.sharedWorkspace = sharedWorkspace
        self.slot = slot
    }

    public init(
        row: SidebarModel.Row, fallbackBranch: String? = nil, account: SidebarAccountBadge? = nil, slot: SlotStatus? = nil
    ) {
        self.init(
            name: row.name, glyph: row.glyph, runningTasks: row.runningTasks, turnStartedAt: row.turnStartedAt,
            pending: row.pending, git: row.git, hasAgent: row.hasAgent,
            fallbackBranch: fallbackBranch, account: account, sharedWorkspace: row.sharedWorkspace, slot: slot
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
    /// The subtitle's git part: branch (with ↑/↓ when non-zero), then `+a −d`, or `clean`.
    struct Git: Equatable, Sendable {
        var branch: String?
        var ahead: String?
        var behind: String?
        var added: String?
        var removed: String?
        /// "n files" for changed files without a line stat (untracked or binary only); nil when there is a stat.
        var files: String?
        /// The summary says nothing changed (not claimed without a summary).
        var isClean: Bool

        init(
            branch: String?, ahead: String? = nil, behind: String? = nil, added: String? = nil, removed: String? = nil,
            files: String? = nil, isClean: Bool
        ) {
            self.branch = branch
            self.ahead = ahead
            self.behind = behind
            self.added = added
            self.removed = removed
            self.files = files
            self.isClean = isClean
        }
    }

    static func git(_ git: GitSummary?, fallbackBranch: String?) -> Git? {
        guard let git else { return fallbackBranch.map { Git(branch: $0, isClean: false) } }
        let changed = git.additions > 0 || git.deletions > 0
        return Git(
            branch: git.branch ?? fallbackBranch,
            ahead: git.ahead > 0 ? "↑\(git.ahead)" : nil,
            behind: git.behind > 0 ? "↓\(git.behind)" : nil,
            added: changed ? "+\(capped(git.additions))" : nil,
            removed: changed ? "−\(capped(git.deletions))" : nil,
            files: !changed && git.dirtyFiles > 0 ? fileCount(git.dirtyFiles) : nil,
            isClean: !changed && git.dirtyFiles == 0
        )
    }

    /// A line count for the subtitle: past 999 it reads "999+" (a huge diff never widens the row).
    private static func capped(_ count: Int) -> String { count > 999 ? "999+" : "\(count)" }

    private static func fileCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 file", bundle: #bundle) : String(localized: "\(count) files", bundle: #bundle)
    }

    /// The `+a −d` colours: diff green/red, or white on a selected (accent-filled) row.
    struct DiffTone: Equatable {
        var added: Color
        var removed: Color
    }

    static func diffTone(selected: Bool) -> DiffTone {
        selected ? DiffTone(added: .white, removed: .white) : DiffTone(added: .diffAdded, removed: .diffRemoved)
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
        glyph == .idle ? nil : String(localized: StatusGlyphStyle(state: glyph, selected: false).label)
    }

    /// Only a working turn shows its elapsed time: it is the only state that re-reads it (`ElapsedSchedule.ticks`), so a
    /// waiting row's time would freeze where it was computed.
    private static func elapsedText(_ content: SidebarRowContent, now: Date) -> String? {
        guard ElapsedSchedule.ticks(content), let start = content.turnStartedAt else { return nil }
        return elapsed(now.timeIntervalSince(start))
    }

    /// The tooltip: the state, with a working turn's elapsed time ("Working 28s"); nil while idle.
    static func help(_ content: SidebarRowContent, now: Date) -> String? {
        guard let state = stateWords(content.glyph) else { return nil }
        guard let elapsed = elapsedText(content, now: now) else { return state }
        return String(localized: "\(state) \(elapsed)", bundle: #bundle)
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

    /// Whether the row has a subtitle line: the git part, provider mark, account or shared-folder marker.
    static func showsSubtitle(_ content: SidebarRowContent, provider: ProviderBadge.Label?, showsDetails: Bool) -> Bool {
        guard showsDetails else { return false }
        return git(content.git, fallbackBranch: content.fallbackBranch) != nil || provider != nil || content.account != nil
            || content.sharedWorkspace
    }

    /// Name, state, elapsed time, pending tool, the queue chip's full text, "N running task(s)", "Provider: <name>", "Account: <label>", "Another
    /// session uses this folder", branch, change summary.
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
        if let git = git(content.git, fallbackBranch: content.fallbackBranch) {
            if let branch = git.branch { parts.append(String(localized: "Branch \(branch)", bundle: #bundle)) }
            if let summary = content.git {
                if summary.ahead > 0 { parts.append(String(localized: "\(summary.ahead) ahead", bundle: #bundle)) }
                if summary.behind > 0 { parts.append(String(localized: "\(summary.behind) behind", bundle: #bundle)) }
                if git.added != nil {
                    parts.append(String(localized: "\(summary.additions) added, \(summary.deletions) removed", bundle: #bundle))
                } else if summary.dirtyFiles > 0 {
                    parts.append(
                        summary.dirtyFiles == 1
                            ? String(localized: "1 file changed", bundle: #bundle)
                            : String(localized: "\(summary.dirtyFiles) files changed", bundle: #bundle)
                    )
                } else if git.isClean {
                    parts.append(String(localized: "No changes", bundle: #bundle))
                }
            }
        }
        return parts.joined(separator: ", ")
    }
}
