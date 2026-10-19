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

    /// Whether a session row or header names its account: once any account besides Default exists (the daemon never
    /// lists Default), or when the pin isn't Default (a dangling pin must stay visible).
    public static func showsBadge(for id: AccountID?, in accounts: [Account]) -> Bool {
        !accounts.isEmpty || (id != nil && id != Account.defaultID)
    }

    /// Once Claude has a conversation the session's account can't change (it would lose the transcript).
    public static func isLocked(_ session: Session) -> Bool {
        session.agents.contains { $0.claudeSessionID != nil }
    }
}
