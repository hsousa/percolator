import Foundation
import os
import PercolatorProtocol

/// Accounts: what a session or project pins, and what a removed account leaves behind.
extension SessionManager {
    /// The pin to store for a requested account: nil for none or the default account (the person's own login), the id
    /// for a registered account, and `accountUnavailable` for anything else (a pin never falls back to the default).
    func validatedAccount(_ id: AccountID?) async throws -> AccountID? {
        guard let id, id != Account.defaultID else { return nil }
        guard await accounts.account(id) != nil else {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) doesn't exist.")
        }
        return id
    }

    /// A project default to store: nil (inherit the global), `"default"` (explicit Default), a registered id, else `accountUnavailable`.
    func validatedProjectDefault(_ id: AccountID?) async throws -> AccountID? {
        id == Account.defaultID ? id : try await validatedAccount(id)
    }

    /// After `id` has been removed from the registry: projects defaulting to it inherit the global again, and the agents of
    /// non-archived sessions pinned to it are stopped, since their processes run under the removed login. Stopping is what
    /// archive does to idle agents (the process goes, a turn in flight ends interrupted); nothing is archived and the pins
    /// stay, dangling, so prompts fail with `accountUnavailable` until the session is re-pinned. Hand-off terminals (the
    /// person's own `claude --resume` TUI) are left alone: closing one would end their terminal under them.
    func releaseAccount(_ id: AccountID) async {
        for project in await store.snapshot.projects where project.defaultAccountID == id {
            do {
                _ = try await store.updateProject(project.id) { if $0.defaultAccountID == id { $0.defaultAccountID = nil } }
            } catch {
                Self.logger.error("Couldn't clear the default account of \(project.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        let pinned = await store.snapshot.sessions.filter { $0.status != .archived && $0.accountID == id }
        await agents.stop(pinned.flatMap { $0.agents.map(\.id) })
    }

    /// Sets the account new sessions in the project pin unless they ask for another: nil inherits the global default,
    /// `"default"` is explicitly the Default account (`validatedProjectDefault`).
    public func setProjectDefaultAccount(_ params: SetProjectAccountParams) async throws -> Project {
        guard await store.project(params.projectID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let account = try await validatedProjectDefault(params.accountID)
        let project: Project
        do {
            project = try await store.updateProject(params.projectID) { $0.defaultAccountID = account }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's account: \(error.localizedDescription)")
        }
        return await withHome(project)
    }

    /// Re-pins the session. Only until its first prompt: once any agent has a Claude conversation, that conversation
    /// belongs to the account's login, so the pin is locked. Takes the session's operation guard, so it can't slip in
    /// between a first prompt reading the pin and recording its conversation.
    public func setSessionAccount(_ params: SetAccountParams) async throws -> Session {
        guard await store.session(params.sessionID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        let account = try await validatedAccount(params.accountID)
        try await beginOperation(on: params.sessionID)
        defer { endOperation(on: params.sessionID) }
        guard let current = await store.session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        }
        guard !current.agents.contains(where: { $0.claudeSessionID != nil }) else {
            throw ProtocolError(code: .accountLocked, message: "\(current.name) already has a conversation; its account can't change.")
        }
        let updated: Session
        do {
            // A limit is the old account's: the new pin starts with none (and no reset timer, below).
            updated = try await store.updateSession(current.id) { session in
                session.accountID = account
                for index in session.agents.indices { session.agents[index].limit = nil }
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the session's account: \(error.localizedDescription)")
        }
        await agents.dropLimitTimers(of: updated.agents.map(\.id), in: updated.id)
        return updated
    }
}
