import Foundation
import PercolatorProtocol

/// What a project page's Overview shows (#892, ADR 0020): the client-side page a selected project header opens.
/// Pure, from the store's values; editing is the page's Settings, New Session the existing sheet.
public struct ProjectPageModel: Equatable, Sendable {
    public struct HistoryRow: Equatable, Sendable, Identifiable {
        public let id: SessionID
        public let name: String
        /// The worktree's branch; nil for a root session or a detached HEAD.
        public let branch: String?
        public let lastActivityAt: Date
    }

    /// An agent closed in the project's workspace; `agent.reopen` brings it back.
    public struct ClosedChat: Equatable, Sendable, Identifiable {
        public let id: AgentID
        /// The person's name for it, else its first prompt's; nil without either (its provider's shows).
        public let name: String?
        public let provider: ProviderID
    }

    /// The project's name.
    public let title: String
    /// "<path> · <branch>": the branch of the project folder's checkout as a live root session reports it; the path alone
    /// without one.
    public let location: String
    /// The project's live (not archived) sessions, its workspace left out.
    public let liveCount: Int
    /// Live sessions holding a pending approval or question (`Session.firstPendingRequest`), or work to approve
    /// for landing; the workspace counts here.
    public let needsYouCount: Int
    /// "<held> held · <free> free" for a git project (counts unknown read 0); nil outside git (no worktrees).
    public let worktrees: String?
    /// What New Session's defaults make: "<provider> · <account>[ · <workspace>]" (workspace only in a git project).
    public let defaults: String
    /// The project's archived sessions, most recent activity first, then id.
    public let history: [HistoryRow]
    /// The workspace's closed chats, last closed first; empty without a workspace (none opened yet, or an older daemon).
    public let closedChats: [ClosedChat]

    /// "<live>" or "<live> · <n> needs you".
    public var liveSummary: String {
        needsYouCount == 0 ? "\(liveCount)" : String(localized: "\(liveCount) · \(needsYouCount) needs you")
    }

    /// `sessions` may hold any project's, live and archived, a session more than once (the later copy wins).
    /// `globalDefaults` = `DaemonStore.defaultAccountIDs`;
    /// `landingApprovals` = `DaemonStore.landingApprovals`;
    /// `providerName` names a provider (`ProviderDisplay.name`);
    /// `workspace` = `DaemonStore.workspace(of:)`, whose own read follows its closed agents (the sidebar's doesn't).
    public init(
        project: Project, sessions: [Session], accounts: [Account], globalDefaults: [ProviderID: AccountID],
        landingApprovals: Set<SessionID> = [], workspace: Session? = nil, providerName: (ProviderID) -> String
    ) {
        title = project.name
        var byID: [SessionID: Session] = [:]
        for session in sessions where session.projectID == project.id { byID[session.id] = session }
        if let workspace, workspace.projectID == project.id { byID[workspace.id] = workspace }
        let mine = Array(byID.values)
        let live = mine.filter { $0.status != .archived }
        let branch = live
            .filter { if case .root = $0.workspace { true } else { false } }
            .sorted { $0.id.description < $1.id.description }
            .lazy.compactMap { $0.git?.branch }.first
        location = branch.map { "\(project.path) · \($0)" } ?? project.path
        // The project's own chats show on its row and their tabs.
        let counted = live.filter { $0.id != project.workspaceSessionID }
        liveCount = counted.count
        needsYouCount = counted.count { $0.firstPendingRequest != nil || landingApprovals.contains($0.id) }
        if project.isGitRepository {
            let counts = project.worktreePool ?? WorktreePoolCounts(free: 0, held: 0)
            worktrees = String(localized: "\(counts.held) held · \(counts.free) free")
        } else {
            worktrees = nil
        }
        // Configured-default sites read `defaultProvider ?? .claude` (Client AGENTS.md).
        let provider = project.defaultProvider ?? .claude
        let account = AccountDisplay.effectiveDefault(project: project.defaultAccountID, global: globalDefaults[provider])
        var parts = [providerName(provider), AccountDisplay.label(for: account, in: accounts)]
        if project.isGitRepository {
            let choice = DefaultWorkspaceSetting(project: project).choice
            parts += DefaultWorkspaceSetting.choices.filter { $0.value == choice }.map(\.title)
        }
        defaults = parts.joined(separator: " · ")
        history = Self.history(of: project.id, in: mine)
        closedChats = (project.workspaceSessionID.flatMap { byID[$0] }?.closedAgents ?? []).reversed().map {
            ClosedChat(id: $0.id, name: $0.name ?? $0.title, provider: $0.resolvedProvider)
        }
    }

    /// `project`'s archived sessions in `sessions`, most recent activity first (then id).
    static func history(of project: ProjectID, in sessions: [Session]) -> [HistoryRow] {
        sessions
            .filter { $0.projectID == project && $0.status == .archived }
            .sorted { lhs, rhs in
                lhs.lastActivityAt != rhs.lastActivityAt ? lhs.lastActivityAt > rhs.lastActivityAt : lhs.id.description < rhs.id.description
            }
            .map { session in
                HistoryRow(id: session.id, name: session.name, branch: SettingsModel.branch(of: session), lastActivityAt: session.lastActivityAt)
            }
    }
}

/// A project page's two parts (#892): the Overview and the project's Settings.
public enum ProjectPageTab: String, CaseIterable, Hashable, Sendable {
    case overview, settings

    public var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .settings: String(localized: "Settings")
        }
    }
}
