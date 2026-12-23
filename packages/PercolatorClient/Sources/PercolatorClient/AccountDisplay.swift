import Foundation
import PercolatorProtocol

/// How views show an account reference (a session's pin, a project's default).
public enum AccountDisplay {
    public enum Status: Equatable, Sendable { case ok, needsReauth, unavailable }

    /// nil and the System ids read "System" even before the daemon lists them.
    public static func label(for id: AccountID?, in accounts: [Account]) -> String {
        if let account = accounts.first(where: { $0.id == (id ?? Account.defaultID) }) { return account.label }
        return id == nil || Account.isSystem(id!) ? systemLabel : unavailableLabel
    }

    // PercolatorClient has no resource bundle (`#bundle` needs one), so these resolve in the app's main bundle.
    /// The System account's name (the person's own login, `~/.claude` for Claude).
    public static var systemLabel: String { String(localized: "System") }
    /// What a reference to a removed or unknown account reads.
    public static var unavailableLabel: String { String(localized: "Unavailable account") }

    /// `provider` is the session's: nil or a System id is that provider's own System account, whose sign-in state it is
    /// (a Codex session never takes Claude's).
    public static func status(for id: AccountID?, in accounts: [Account], provider: ProviderID = .claude) -> Status {
        let key = id.flatMap { Account.isSystem($0) ? nil : $0 } ?? Account.systemID(for: provider)
        if let account = accounts.first(where: { $0.id == key }) { return account.needsReauth ? .needsReauth : .ok }
        return id == nil || Account.isSystem(id!) ? .ok : .unavailable
    }

    /// The account new sessions in a project start on: the project's default, else the global default; the Default account
    /// (explicit `default`, or nothing) is nil.
    public static func effectiveDefault(project: AccountID?, global: AccountID?) -> AccountID? {
        let id = project ?? global
        return id.flatMap { Account.isSystem($0) ? nil : $0 }
    }

    /// Whether a session row names its account: only when it deviates from what the person chose as the default (the
    /// project's default, else the global default, else Default), or when the account needs attention (signed out, or gone).
    public static func showsBadge(
        for id: AccountID?, projectDefault: AccountID?, globalDefault: AccountID?, in accounts: [Account],
        provider: ProviderID = .claude
    ) -> Bool {
        normalized(id) != normalized(effectiveDefault(project: projectDefault, global: globalDefault))
            || status(for: id, in: accounts, provider: provider) != .ok
    }

    private static func normalized(_ id: AccountID?) -> AccountID {
        guard let id, !Account.isSystem(id) else { return Account.defaultID }
        return id
    }

    /// Once an agent has a conversation, changing its account needs `restart`, which clears the conversation; the app
    /// confirms first.
    public static func isLocked(_ agent: Agent) -> Bool { agent.conversationID != nil }

    /// The agent whose account a session row names: the only one, or with several the first whose account needs attention
    /// (their accounts differ, and each agent's own tab names its own). Nil: the row names none.
    public static func rowAgent(of session: Session, in accounts: [Account]) -> Agent? {
        session.soleAgent ?? session.agents.first { status(for: $0.accountID, in: accounts, provider: $0.resolvedProvider) != .ok }
    }
}

/// Which accounts an account surface offers, and which global default it reads: those of the agent's or project's
/// provider only, since the daemon refuses another provider's account (`accountUnavailable`). Pure.
public enum ProviderAccounts {
    /// The provider a project's default account must belong to: its default provider, else Claude.
    public static func provider(of project: Project) -> ProviderID { project.defaultProvider ?? .claude }

    /// The accounts of one provider, in the given order.
    public static func accounts(for provider: ProviderID, in accounts: [Account]) -> [Account] {
        accounts.filter { ProviderID($0.provider) == provider }
    }

    /// That provider's global default (nil: System).
    public static func globalDefault(for provider: ProviderID, in defaults: [ProviderID: AccountID]) -> AccountID? { defaults[provider] }

    /// The project's default only while it applies to `provider`: the daemon skips one that belongs to another provider
    /// (`default` always applies); one no account matches (removed) is kept, so a picker can warn about it.
    public static func applicableProjectDefault(_ projectDefault: AccountID?, for provider: ProviderID, in accounts: [Account]) -> AccountID? {
        if let projectDefault, let owner = Account.systemProvider(of: projectDefault), owner != provider { return nil }
        guard let projectDefault, !Account.isSystem(projectDefault),
              let account = accounts.first(where: { $0.id == projectDefault })
        else { return projectDefault }
        return ProviderID(account.provider) == provider ? projectDefault : nil
    }

    /// Whether a session row names `agent`'s account (`AccountDisplay.showsBadge`), judged against the defaults of its
    /// provider.
    public static func showsBadge(
        for agent: Agent, projectDefault: AccountID?, globalDefaults: [ProviderID: AccountID], in accounts: [Account]
    ) -> Bool {
        let provider = agent.resolvedProvider
        return AccountDisplay.showsBadge(
            for: agent.accountID, projectDefault: applicableProjectDefault(projectDefault, for: provider, in: accounts),
            globalDefault: globalDefault(for: provider, in: globalDefaults), in: accounts, provider: provider)
    }
}
