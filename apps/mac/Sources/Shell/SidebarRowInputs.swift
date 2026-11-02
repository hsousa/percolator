import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What a sidebar row or project header hands its PercolatorUI view, from the row, its session and the store's
/// accounts. Pure, so the mapping is tested without a window.
enum SidebarRowInputs {
    /// The view's content: the row's fields, the branch the session was made on (shown until git reports one) and the
    /// account when it is worth naming.
    static func content(
        for row: SidebarModel.Row, session: Session?, account: SidebarAccountBadge? = nil, slot: SlotStatus? = nil
    ) -> SidebarRowContent {
        SidebarRowContent(row: row, fallbackBranch: session.flatMap(fallbackBranch(of:)), account: account, slot: slot)
    }

    /// The worktree's branch from creation (`Workspace.worktree.branch`); nil for the root or a detached HEAD.
    static func fallbackBranch(of session: Session) -> String? {
        if case let .worktree(_, branch, _, _) = session.workspace { return branch }
        return nil
    }

    /// The session's account, only when it isn't the effective default for its provider (or needs attention).
    static func account(
        for session: Session, projectDefault: AccountID?, globalDefaults: [ProviderID: AccountID], accounts: [Account],
        providerName: (ProviderID) -> String
    ) -> SidebarAccountBadge? {
        guard ProviderAccounts.showsBadge(
            for: session, projectDefault: projectDefault, globalDefaults: globalDefaults, in: accounts)
        else { return nil }
        return SidebarAccountBadge(
            label: AccountDisplay.label(for: session.accountID, in: accounts),
            needsAttention: AccountDisplay.status(
                for: session.accountID, in: accounts, provider: ProviderAccounts.provider(of: session)) != .ok,
            providerName: providerName(
                ProviderDisplay.badgeProvider(accountID: session.accountID, accounts: accounts, agents: session.agents))
        )
    }

    /// The request the row's Allow / Deny answer: only an approval (a question is answered in the conversation).
    static func respondableRequest(_ row: SidebarModel.Row) -> String? {
        guard let pending = row.pending, pending.kind == .approval else { return nil }
        return pending.requestID
    }
}

/// Which project header the pointer is over. A header's exit can arrive after the next header's enter, so leaving one
/// clears only that one.
struct SidebarHover: Equatable {
    private(set) var header: ProjectID?

    func isHovering(_ id: ProjectID) -> Bool { header == id }

    mutating func set(_ id: ProjectID, hovering: Bool) {
        if hovering {
            header = id
        } else if header == id {
            header = nil
        }
    }
}
