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
        session.agents.contains { $0.claudeSessionID != nil }
    }
}
