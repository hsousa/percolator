import Foundation
import os
import PercolatorProtocol

/// Accounts: what a session or project pins, and what a removed account leaves behind.
extension SessionManager {
    /// The pin to store for a requested account of a session running `provider`: nil for none or the default account (the
    /// person's own login), the id for a registered account of that provider, and `accountUnavailable` for anything else,
    /// another provider's account included (a pin never falls back to the default).
    func validatedAccount(_ id: AccountID?, provider: ProviderID) async throws -> AccountID? {
        guard let id else { return nil }
        if Account.isSystem(id) {
            if let owner = Account.systemProvider(of: id), owner != provider {
                throw ProtocolError(code: .accountUnavailable, message: "Account \(id) is not a \(provider) account.")
            }
            return nil
        }
        guard let account = await accounts.account(id) else {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) doesn't exist.")
        }
        guard account.provider == provider.rawValue else {
            throw ProtocolError(code: .accountUnavailable, message: "Account \(id) is not a \(provider) account.")
        }
        return id
    }

    /// A project default to store: nil (inherit the global), `"default"` (explicit Default), a registered id of the
    /// project's provider (`Project.defaultProvider`, else Claude), else `accountUnavailable`.
    func validatedProjectDefault(_ id: AccountID?, provider: ProviderID) async throws -> AccountID? {
        if let id, Account.isSystem(id) { _ = try await validatedAccount(id, provider: provider); return id }
        return try await validatedAccount(id, provider: provider)
    }

    /// The pin a new session of `provider` gets: the request's account, else the project's default when it is `"default"`
    /// or an account of `provider` (one of another provider is skipped, not an error), else `provider`'s host-wide
    /// default. A named or stored account that doesn't exist, or the request's of another provider, is
    /// `accountUnavailable`; nothing falls back to the Default account.
    func accountForNewSession(request: AccountID?, project: Project, provider: ProviderID) async throws -> AccountID? {
        if let request { return try await validatedAccount(request, provider: provider) }
        if let projectDefault = project.defaultAccountID {
            if Account.isSystem(projectDefault) {
                // A System default of another provider is skipped like an account of another provider.
                if let owner = Account.systemProvider(of: projectDefault), owner != provider {
                    return try await validatedAccount(await accounts.defaultAccountID(for: provider), provider: provider)
                }
                return nil
            }
            // A dangling project default still fails (validatedAccount); only a real account of another provider is skipped.
            if let account = await accounts.account(projectDefault), account.provider != provider.rawValue {
                return try await validatedAccount(await accounts.defaultAccountID(for: provider), provider: provider)
            }
            return try await validatedAccount(projectDefault, provider: provider)
        }
        return try await validatedAccount(await accounts.defaultAccountID(for: provider), provider: provider)
    }

    /// After `id` has been removed from the registry: projects defaulting to it inherit the global again, and the agents of
    /// non-archived sessions pinned to it are stopped, since their processes run under the removed login. Stopping is what
    /// archive does to idle agents (the process goes, a turn in flight ends interrupted); nothing is archived and the pins
    /// stay, dangling, so prompts fail with `accountUnavailable` until the session is re-pinned. Hand-off terminals (the
    /// person's own `claude --resume` TUI) are left alone: closing one would end their terminal under them.
    func releaseAccount(_ id: AccountID) async {
        await rememberedProjects.clearAccount(id)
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
        guard let current = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let account = try await validatedProjectDefault(params.accountID, provider: current.defaultProvider ?? .claude)
        let project: Project
        do {
            project = try await store.updateProject(params.projectID) { $0.defaultAccountID = account }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's account: \(error.localizedDescription)")
        }
        return await withHome(project)
    }

    /// Sets the provider and account new sessions in the project start with, together: either both are stored or neither
    /// (an unregistered provider is `providerUnavailable`, an account that isn't the provider's `accountUnavailable`;
    /// one whose binary is missing is accepted, as for a project's home). `accountID` nil inherits the provider's global
    /// default (`validatedProjectDefault`). Existing agents keep the provider they were created with. A provider change
    /// removes the User layer's `agent.model`/`effort`/`permissionMode` (the old provider's values: a model id passes
    /// `keepingValid`, which checks only its shape): from `.percolator.local.json` (git; never `.percolator.json`, whose
    /// values `keepingValid` filters) and from `userSettings`, in the same `projectSettings.update` as the default (one
    /// upsert), then running agents are reconciled. A local file that can't be written (symbolic link, invalid) refuses
    /// the change before anything is stored.
    public func setProjectDefault(_ params: SetProjectDefaultParams) async throws -> Project {
        guard let before = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let provider = params.provider ?? .claude
        guard await agents.registeredProviderInfo(provider, project: before) != nil else {
            throw ProtocolError(code: .providerUnavailable, message: ProviderInfo.unknown(provider).unavailableReason ?? "Unknown provider")
        }
        let account = try await validatedProjectDefault(params.accountID, provider: provider)
        let switches = (before.defaultProvider ?? .claude) != provider
        let defaults: ProjectMutation = {
            $0.defaultProvider = provider == .claude ? nil : provider
            $0.defaultAccountID = account
        }
        guard switches else {
            let stored: Project
            do {
                stored = try await store.updateProject(params.projectID, defaults)
            } catch {
                throw ProtocolError(code: .internalError, message: "Couldn't save the project's default: \(error.localizedDescription)")
            }
            return await withHome(stored)
        }
        let sessions = await store.sessions(in: params.projectID)
        let read = await configs.layers(for: before)
        let snapshot = read.config
        let agentKeys: [ProjectSettingKey] = [.model, .effort, .permissionMode]
        var repin: ProjectMutation?
        if before.isGitRepository {
            let local = URL(fileURLWithPath: before.path, isDirectory: true).appending(path: ConfigLoader.localFileName)
            do {
                for key in agentKeys { try Self.apply(.remove, key: key, to: local) }
            } catch {
                // An earlier key may be gone already: the settings show the file's state.
                let previous = await projectSettings.refreshReportingPrevious(params.projectID).previous
                await reconcileAgents(previousConfig: previous ?? snapshot, sessions: sessions)
                throw error
            }
            // The mode the daemon just removed leaves the local file's pin behind it (#517).
            if read.layers.local?.settingValue(.permissionMode) != nil {
                repin = await localRepin(before, before: read, wroteMode: nil)
            }
        }
        let mutation = Self.combine(defaults) { [repin] project in
            repin?(&project)
            guard var settings = project.userSettings else { return }
            for key in agentKeys { settings[key] = nil }
            project.userSettings = settings.isEmpty ? nil : settings
        }
        let previous: ResolvedConfig?
        do {
            previous = try await projectSettings.update(params.projectID, mutation).previous
        } catch {
            let refreshed = await projectSettings.refreshReportingPrevious(params.projectID).previous
            await reconcileAgents(previousConfig: refreshed ?? snapshot, sessions: sessions)
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's default: \(error.localizedDescription)")
        }
        await reconcileAgents(previousConfig: previous ?? snapshot, sessions: sessions)
        guard let stored = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        return await withHome(stored)
    }

    /// Re-pins the session. Locked once a conversation exists unless `restart`: that conversation belongs to the account's
    /// login, so without `restart` a session with any agent's Claude conversation is `accountLocked`. With `restart` every
    /// started agent is cleared as `clearAgent` clears one (its refusals checked for all of them before anything stops or is
    /// written, so a refusal changes nothing) and the pin set, in one write under one guard hold; clearing in a missing
    /// workspace is refused (`invalidRequest`; with no conversation it is a plain set). The pin a started session already has
    /// is a no-op, `restart` or not (never `accountLocked`); with `restart` so is a never-prompted one's. If saving fails after the processes stopped, the agents stay stopped with their old ids and the session keeps
    /// its old pin: the next prompt relaunches under it. Takes the session's operation guard, so it can't slip in between a
    /// first prompt reading the pin and recording its conversation. Any re-pin drops every agent's limit and its reset timer
    /// (a limit is the old account's).
    public func setSessionAccount(_ params: SetAccountParams) async throws -> Session {
        guard await store.session(params.sessionID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        let provider = await store.session(params.sessionID)?.agents.first?.resolvedProvider ?? .claude
        let account = try await validatedAccount(params.accountID, provider: provider)
        try await beginOperation(on: params.sessionID)
        defer { endOperation(on: params.sessionID) }
        guard let current = await store.session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        }
        let restart = params.restart == true
        let started = current.agents.filter { $0.conversationID != nil }
        // Compared in stored form: the System account is stored as no pin. Re-choosing a started session's own pin is a
        // no-op with or without `restart` (not `accountLocked`); on a never-prompted one a plain set still re-writes it,
        // dropping its limits.
        if account == current.accountID, restart || !started.isEmpty { return current }
        guard started.isEmpty || restart else {
            throw ProtocolError(code: .accountLocked, message: "\(current.name) already has a conversation; its account can't change.")
        }
        if !started.isEmpty {
            // As `clearAgent`: nothing is cleared in a missing workspace (with no conversation it is a plain set).
            guard current.status != .missing else {
                throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s workspace is missing")
            }
            try await checkClearable(started, of: current)
        }
        // The processes go first: nothing may append to an old conversation once the store says it is gone.
        for agent in started { await agents.stopForClear(agent.id) }
        let cleared = Set(started.map(\.id))
        let updated: Session
        do {
            // A limit is the old account's: the new pin starts with none (and no reset timer, below).
            updated = try await store.updateSession(current.id) { session in
                if !cleared.isEmpty { Self.resetConversations(of: cleared, in: &session) }
                session.accountID = account
                for index in session.agents.indices { session.agents[index].limit = nil }
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the session's account: \(error.localizedDescription)")
        }
        for agent in started { await agents.finishClear(agent.id, in: updated) }
        await agents.dropLimitTimers(of: updated.agents.map(\.id), in: updated.id)
        return updated
    }
}
