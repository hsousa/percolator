import Foundation
import PercolatorProtocol

/// How views show an account reference (a session's pin, a project's default).
public enum AccountDisplay {
    public enum Status: Equatable, Sendable { case ok, needsReauth, unavailable }

    /// nil and the default id read "Default" even before the daemon lists it.
    public static func label(for id: AccountID?, in accounts: [Account]) -> String {
        if let account = accounts.first(where: { $0.id == (id ?? Account.defaultID) }) { return account.label }
        return id == nil || id == Account.defaultID ? defaultLabel : unavailableLabel
    }

    // PercolatorClient has no resource bundle (`#bundle` needs one), so these resolve in the app's main bundle.
    /// The Default account's name (the person's own `~/.claude` login).
    public static var defaultLabel: String { String(localized: "Default") }
    /// What a reference to a removed or unknown account reads.
    public static var unavailableLabel: String { String(localized: "Unavailable account") }

    public static func status(for id: AccountID?, in accounts: [Account]) -> Status {
        if let account = accounts.first(where: { $0.id == (id ?? Account.defaultID) }) { return account.needsReauth ? .needsReauth : .ok }
        return id == nil || id == Account.defaultID ? .ok : .unavailable
    }

    /// The account new sessions in a project start on: the project's default, else the global default; the Default account
    /// (explicit `default`, or nothing) is nil.
    public static func effectiveDefault(project: AccountID?, global: AccountID?) -> AccountID? {
        let id = project ?? global
        return id == Account.defaultID ? nil : id
    }

    /// Whether a session row names its account: only when it deviates from what the person chose as the default (the
    /// project's default, else the global default, else Default), or when the account needs attention (signed out, or gone).
    public static func showsBadge(
        for id: AccountID?, projectDefault: AccountID?, globalDefault: AccountID?, in accounts: [Account]
    ) -> Bool {
        normalized(id) != normalized(effectiveDefault(project: projectDefault, global: globalDefault))
            || status(for: id, in: accounts) != .ok
    }

    private static func normalized(_ id: AccountID?) -> AccountID { id ?? Account.defaultID }

    /// Once Claude has a conversation the session's account can't change (it would lose the transcript).
    public static func isLocked(_ session: Session) -> Bool {
        session.agents.contains { $0.conversationID != nil }
    }
}

/// Which accounts an account surface offers, and which global default it reads: those of the session's or project's
/// provider only, since the daemon refuses another provider's account (`accountUnavailable`). Pure.
public enum ProviderAccounts {
    /// The provider a session's account must belong to: its first agent's (as the daemon checks a pin), else Claude.
    public static func provider(of session: Session) -> ProviderID { session.agents.first?.resolvedProvider ?? .claude }

    /// The provider a project's default account must belong to: its default provider, else Claude.
    public static func provider(of project: Project) -> ProviderID { project.defaultProvider ?? .claude }

    /// The accounts of one provider, in the given order.
    public static func accounts(for provider: ProviderID, in accounts: [Account]) -> [Account] {
        accounts.filter { ProviderID($0.provider) == provider }
    }

    /// That provider's global default (nil: Default).
    public static func globalDefault(for provider: ProviderID, in defaults: [ProviderID: AccountID]) -> AccountID? { defaults[provider] }

    /// The project's default only while it applies to `provider`: the daemon skips one that belongs to another provider
    /// (`default` always applies); one no account matches (removed) is kept, so a picker can warn about it.
    public static func applicableProjectDefault(_ projectDefault: AccountID?, for provider: ProviderID, in accounts: [Account]) -> AccountID? {
        guard let projectDefault, projectDefault != Account.defaultID,
              let account = accounts.first(where: { $0.id == projectDefault })
        else { return projectDefault }
        return ProviderID(account.provider) == provider ? projectDefault : nil
    }

    /// Whether a session row names its account (`AccountDisplay.showsBadge`), judged against the defaults of the
    /// session's provider.
    public static func showsBadge(
        for session: Session, projectDefault: AccountID?, globalDefaults: [ProviderID: AccountID], in accounts: [Account]
    ) -> Bool {
        let provider = provider(of: session)
        return AccountDisplay.showsBadge(
            for: session.accountID, projectDefault: applicableProjectDefault(projectDefault, for: provider, in: accounts),
            globalDefault: globalDefault(for: provider, in: globalDefaults), in: accounts)
    }
}
