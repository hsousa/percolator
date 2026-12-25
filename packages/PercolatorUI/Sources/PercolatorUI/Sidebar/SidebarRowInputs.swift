import PercolatorClient
import PercolatorProtocol

/// What a sidebar row or project header hands its view, from the row, its session and the store's accounts. Pure, so
/// the mapping is tested without a window. Shared by the Mac sidebar and the iOS sessions list.
public enum SidebarRowInputs {
    /// The view's content: the row's fields, the branch the session was made on (shown until git reports one) and the
    /// account when it is worth naming.
    public static func content(
        for row: SidebarModel.Row, session: Session?, account: SidebarAccountBadge? = nil, slot: SlotStatus? = nil,
        landing: SessionLanding? = nil
    ) -> SidebarRowContent {
        SidebarRowContent(row: row, fallbackBranch: session.flatMap(fallbackBranch(of:)), account: account, slot: slot, landing: landing)
    }

    /// The worktree's branch from creation (`Workspace.worktree.branch`); nil for the root or a detached HEAD.
    public static func fallbackBranch(of session: Session) -> String? {
        if case let .worktree(_, branch, _, _) = session.workspace { return branch }
        return nil
    }

    /// The account of the session's `AccountDisplay.rowAgent`, only when it isn't the effective default for its provider (or needs attention).
    public static func account(
        for session: Session, projectDefault: AccountID?, globalDefaults: [ProviderID: AccountID], accounts: [Account],
        providerName: (ProviderID) -> String
    ) -> SidebarAccountBadge? {
        guard let agent = AccountDisplay.rowAgent(of: session, in: accounts), ProviderAccounts.showsBadge(
            for: agent, projectDefault: projectDefault, globalDefaults: globalDefaults, in: accounts)
        else { return nil }
        return SidebarAccountBadge(
            label: AccountDisplay.label(for: agent.accountID, in: accounts),
            needsAttention: AccountDisplay.status(for: agent.accountID, in: accounts, provider: agent.resolvedProvider) != .ok,
            providerName: providerName(ProviderDisplay.badgeProvider(for: agent, accounts: accounts))
        )
    }

    /// The request the row's Allow / Deny answer: only an approval (a question is answered in the conversation).
    public static func respondableRequest(_ row: SidebarModel.Row) -> String? {
        guard let pending = row.pending, pending.kind == .approval else { return nil }
        return pending.requestID
    }
}
