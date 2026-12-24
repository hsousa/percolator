import Foundation
import os
import PercolatorProtocol

/// The `account.*` requests: changes the registry (`AccountStore`), mirrors it for clients (`StateStore.setAccounts`,
/// which publishes the `accounts` event), signs accounts in through the browser (one `AccountLoginRunning` per
/// provider, picked by `Account.provider`) and reads who an account is signed in as (`refresh`, also run when a sign-in
/// succeeds; the accounts provider's through its status command, another provider's through its `AgentProvider.readIdentity`).
actor AccountService {
    /// Finds `claude` (global config's `claude.binaryPath`, else the shell's `PATH`); nil if it can't.
    typealias BinaryResolver = @Sendable () async -> URL?

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "accounts")

    private let store: AccountStore
    private let state: StateStore
    /// Owns the per-account usage a removed account takes with it.
    private let hostCache: HostCacheStore?
    private let sessions: SessionManager
    /// The browser sign-ins by provider: the accounts provider's (`logins`) and the others' (`providerLogins`).
    private let logins: [ProviderID: any AccountLoginRunning]
    /// Reads an account's identity (`claude auth status`) on refresh.
    private let runner: any CommandRunning
    private let binary: BinaryResolver
    /// The shell environment `claude auth status` runs in, under the account's variables.
    private let environment: @Sendable () async -> [String: String]
    /// Whose CLI reads an account's identity: the accounts' provider.
    private let provider: any AgentProvider
    /// Told when an account's sign-in succeeded (after its refresh), with the account's provider: the daemon probes it
    /// with that provider's prober for its catalog, plan and usage.
    private let onSignedIn: (@Sendable (AccountID, ProviderID) async -> Void)?
    /// Given a usage key and its provider on `usage.refresh` (`refreshUsage`): the daemon asks that provider's prober.
    private let onUsageRefresh: (@Sendable (AccountID, ProviderID) async -> Void)?
    /// How the other providers read their accounts' identity (`AgentProvider.readIdentity`), by provider.
    private let identitySources: [ProviderID: AccountIdentitySource]
    /// Where an identity reader's process runs (its cwd) and the registry that tracks it.
    private let registry: ProcessGroupRegistry
    private let home: URL
    /// Each refresh's ticket, in start order; an identity write records its ticket per account (`lastWrittenTicket`)
    /// and a read whose ticket is older than the last write is dropped: the newest read wins whatever order they finish
    /// in (a slow refresh never undoes what a sign-in's refresh found).
    private var nextRefreshTicket = 0
    private var lastWrittenTicket: [AccountID: Int] = [:]
    /// The providers that get a System account (the person's own login), in the order they are listed.
    private let systemProviders: [ProviderID]
    private var systemAccounts: [Account] = []
    /// Whether a System account's sign-in state is ever read (the executable: `SystemStatusSwitch`); off, a test daemon
    /// never starts that `claude`, not even for an `account.refresh`.
    private let readsSystemStatus: Bool
    /// The startup read of the System accounts' sign-in state, cancelled (and its `claude` killed) at shutdown.
    private var systemRefresh: Task<Void, Never>?
    /// Set by `beginShutdown`: a `startSystemRefresh` racing the stop (a slow `Daemon.start`) starts nothing.
    private var shuttingDown = false

    init(
        store: AccountStore, state: StateStore, sessions: SessionManager, logins: any AccountLoginRunning,
        providerLogins: [ProviderID: any AccountLoginRunning] = [:], identitySources: [ProviderID: AccountIdentitySource] = [:],
        runner: any CommandRunning = ProcessRunner(), binary: @escaping BinaryResolver,
        environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
        hostCache: HostCacheStore? = nil, onSignedIn: (@Sendable (AccountID, ProviderID) async -> Void)? = nil,
        onUsageRefresh: (@Sendable (AccountID, ProviderID) async -> Void)? = nil,
        provider: any AgentProvider = AgentProviders.accountsProvider, systemProviders: [ProviderID]? = nil,
        readsSystemStatus: Bool = true, registry: ProcessGroupRegistry = .shared,
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    ) {
        self.identitySources = identitySources
        self.registry = registry
        self.home = home
        self.readsSystemStatus = readsSystemStatus
        self.systemProviders = systemProviders ?? [provider.id]
        self.provider = provider
        self.hostCache = hostCache
        self.onSignedIn = onSignedIn
        self.onUsageRefresh = onUsageRefresh
        self.store = store
        self.state = state
        self.sessions = sessions
        self.logins = providerLogins.merging([provider.id: logins]) { _, accounts in accounts }
        self.runner = runner
        self.binary = binary
        self.environment = environment
    }

    func list() async -> [Account] { systemAccounts + (await store.list()) }

    /// `usage.refresh` (#826): hands the usage key to its provider's prober (`onUsageRefresh`), which decides whether to
    /// probe. `default` = the accounts provider's System account, `default:<p>` provider p's (registered ones only), any
    /// other a stored account's provider. An unknown key does nothing: a popover opening is never an error.
    func refreshUsage(_ key: AccountID) async {
        guard let onUsageRefresh else { return }
        let owner: ProviderID?
        if key == Account.defaultID {
            owner = provider.id
        } else if let system = Account.systemProvider(of: key) {
            owner = systemProviders.contains(system) ? system : nil
        } else {
            owner = await store.account(key).map { ProviderID(rawValue: $0.provider) }
        }
        guard let owner else { return }
        await onUsageRefresh(key, owner)
    }

    // MARK: System accounts

    private static let systemLabel = "System"

    /// Rereads every System account and publishes the list: the accounts provider's through its status command, another
    /// provider's through its identity reader (`identitySources`), each in its Percolator-owned System home (ADR 0054); a
    /// provider with neither is listed without a sign-in state. A read that fails keeps what was known; an explicit
    /// "signed out" clears it.
    func refreshSystemAccounts(readStatus: Bool = true, silently: Bool = false) async {
        var next: [Account] = []
        // The published entry first: a turn may have flagged it signed out (`StateStore.flagSystemNeedsReauth`).
        let published = await state.accounts.filter { Account.isSystem($0.id) }
        for id in systemProviders {
            let systemID = Account.systemID(for: id)
            var account = published.first { $0.id == systemID } ?? systemAccounts.first { $0.id == systemID } ?? Account(
                id: systemID, provider: id.rawValue, label: Self.systemLabel, createdAt: Date(timeIntervalSince1970: 0))
            if readStatus, readsSystemStatus {
                let status: AccountAuthStatus? = id == provider.id ? await readSystemStatus() : await readProviderIdentity(of: nil, provider: id)
                switch status {
                case let .signedIn(identity)?:
                    account.email = identity.email
                    account.orgName = identity.orgName
                    account.subscriptionType = identity.subscriptionType
                    account.needsReauth = false
                case .signedOut?:
                    // Shown as "Signed out" (the same flag a named account's expired login sets).
                    account.email = nil
                    account.orgName = nil
                    account.subscriptionType = nil
                    account.needsReauth = true
                case .unreadable?, nil: break
                }
            }
            next.append(account)
        }
        systemAccounts = next
        if silently { await state.restoreSystemAccounts(next) } else { await state.setSystemAccounts(next) }
    }

    /// Reads the System accounts' sign-in state in the background (`Daemon.start`), after they were listed.
    func startSystemRefresh() {
        guard !shuttingDown else { return }
        systemRefresh = Task { [weak self] in await self?.refreshSystemAccounts() }
    }

    /// The accounts provider's System sign-in, read in its Percolator-owned home (ADR 0054).
    private func readSystemStatus() async -> AccountAuthStatus {
        guard !provider.authStatusArguments.isEmpty, let executable = await binary(),
              let overlay = try? await provider.accountOverlay(for: nil, store: store) else { return .unreadable }
        var environment = await self.environment()
        for name in provider.strippedVariables { environment[name] = nil }
        environment.merge(overlay) { _, new in new }
        guard let result = try? await runner.run(
            executable, arguments: provider.authStatusArguments, currentDirectory: nil, environment: environment,
            timeout: Self.authStatusTimeout
        ) else { return .unreadable }
        return authStatus(of: result)
    }

    /// A run's answer: signed in only from a successful run; an explicit signed out whatever the exit status (Claude
    /// exits 1 when signed out); anything else unreadable.
    private func authStatus(of result: CommandResult) -> AccountAuthStatus {
        let status = provider.authStatus(Data(result.stdout.utf8))
        if result.status == 0 { return status }
        if case .signedOut = status { return .signedOut }
        return .unreadable
    }

    private func refuseSystem(_ id: AccountID) throws {
        guard Account.isSystem(id) else { return }
        let name = (Account.systemProvider(of: id) ?? .claude).rawValue.capitalized
        throw ProtocolError(code: .invalidRequest, message: "System is Percolator's own \(name) sign-in; it can't be renamed or removed.")
    }

    /// Registers an account for `provider` (nil is Claude); `invalidRequest` for a provider that isn't a safe directory name.
    func create(label: String, provider: ProviderID? = nil) async throws -> Account {
        let account = try await store.create(label: label, provider: provider ?? .claude)
        await publish()
        return account
    }

    func rename(_ id: AccountID, label: String) async throws -> Account {
        try refuseSystem(id)
        let account = try await store.rename(id, label: label)
        await publish()
        return account
    }

    /// Sets the provider's (nil is Claude) host-wide default account new sessions use when neither the request nor the
    /// project names one; nil or `"default"` is its Default account, an unregistered id or another provider's account is
    /// `accountUnavailable`. Publishes `accounts.default`. The answer names the provider unless it is Claude.
    func setDefault(_ params: SetDefaultAccountParams) async throws -> DefaultAccount {
        let provider = params.provider ?? .claude
        let stored = try await store.setDefault(params.accountID, provider: provider)
        await publish()
        return DefaultAccount(accountID: stored, provider: provider == .claude ? nil : provider)
    }

    /// Refused with `accountInUse` while agents of non-archived sessions pin the account (closed ones too: their transcripts
    /// go with its directory), unless `force`: those pins then dangle
    /// (their prompts fail with `accountUnavailable` until re-pinned) and their agents are stopped. Either way, projects
    /// defaulting to it go back to inheriting the global default (`SessionManager.releaseAccount`), the global default
    /// goes back to Default if it was this account (`AccountStore.remove`), and its sign-in stops. The account is out of
    /// reach first (`AccountStore.beginRemoval`: a racing prompt or sign-in fails), then its sign-in and agents stop,
    /// then its directory goes, so nothing they write afterwards recreates it.
    func remove(_ id: AccountID, force: Bool) async throws {
        try refuseSystem(id)
        if !force {
            let pinned = await state.snapshot.sessions.filter { $0.status != .archived && $0.ownedAgents.contains { $0.accountID == id } }.count
            if pinned > 0 {
                let what = pinned == 1 ? "1 session uses" : "\(pinned) sessions use"
                throw ProtocolError(code: .accountInUse, message: "\(what) this account")
            }
        }
        // Out of reach first, so a prompt or sign-in racing the cleanup below fails instead of relaunching under it.
        try await store.beginRemoval(id)
        await cancelLogins(id, because: .accountRemoved)
        await sessions.releaseAccount(id)
        do {
            try await store.remove(id)
        } catch {
            await store.cancelRemoval(id)
            throw error
        }
        lastWrittenTicket[id] = nil
        await publish()
        // After the agents are released and the registry no longer knows the account, so a late report is ignored.
        if let hostCache { await hostCache.removeUsage(account: id) } else { await state.removeUsage(account: id) }
    }

    /// Reads who the account is signed in as and stores it, by the account's provider. The accounts provider's (Claude):
    /// `claude auth status --json` under the account's variables, else (the command is missing, fails, times out or
    /// prints something unparsable) the `oauthAccount` in its config directory's `.claude.json`; an explicit
    /// `"loggedIn": false` is final (the config file may hold a stale login) and leaves the account as it was. Another
    /// provider's: its identity reader (`identitySources`, Codex's `account/read` under the account's `CODEX_HOME`); its
    /// "signed out" sets `needsReauth` (who it was stays). A successful read clears `needsReauth`; an unreadable answer,
    /// a reader that can't start, or a provider without one leaves the account as it was.
    /// A System id only rereads the person's own login (`refreshSystemAccounts`); `notFound` for an unknown id.
    @discardableResult
    func refresh(_ id: AccountID) async throws -> Account {
        if Account.isSystem(id) {
            await refreshSystemAccounts()
            guard let account = systemAccounts.first(where: { $0.id == id }) else {
                throw ProtocolError(code: .notFound, message: "No account \(id).")
            }
            return account
        }
        guard let account = await store.account(id) else {
            throw ProtocolError(code: .notFound, message: "No account \(id).")
        }
        let owner = ProviderID(rawValue: account.provider)
        nextRefreshTicket += 1
        let ticket = nextRefreshTicket
        let status: AccountAuthStatus
        // The accounts provider (which may be injected) reads its own and Claude's, the registry's default provider.
        if owner == provider.id || owner == .claude {
            guard let identity = await readIdentity(id) else { return account }
            status = .signedIn(identity)
        } else {
            status = await readProviderIdentity(of: id, provider: owner) ?? .unreadable
        }
        guard ticket > lastWrittenTicket[id, default: 0] else {
            // A newer read wrote meanwhile: its answer stands.
            return await store.account(id) ?? account
        }
        let updated: Account
        switch status {
        case .signedIn(let identity):
            updated = try await store.update(id) { account in
                account.email = identity.email
                account.orgName = identity.orgName
                account.subscriptionType = identity.subscriptionType
                account.needsReauth = false
            }
        case .signedOut:
            guard let current = await store.account(id), !current.needsReauth else { return account }
            updated = try await store.update(id) { $0.needsReauth = true }
        case .unreadable:
            return account
        }
        lastWrittenTicket[id] = ticket
        await publish()
        return updated
    }

    /// `account` (nil: the System login) of `provider` read through that provider's identity reader; nil when it has
    /// none, `.unreadable` when its binary can't be found.
    private func readProviderIdentity(of account: AccountID?, provider id: ProviderID) async -> AccountAuthStatus? {
        guard let source = identitySources[id] else { return nil }
        let (binary, environment) = await source.launch()
        guard let binary else { return .unreadable }
        return await source.provider.readIdentity(
            of: account, store: store, binary: binary, environment: environment, directory: home, registry: registry
        )
    }

    /// How long `claude auth status` may take before the config file is read instead.
    static let authStatusTimeout: Duration = .seconds(15)

    private func readIdentity(_ id: AccountID) async -> AccountIdentity? {
        guard let overlay = try? await provider.accountOverlay(for: id, store: store) else { return nil }
        if let executable = await binary() {
            var environment = await self.environment()
            for name in provider.strippedVariables { environment[name] = nil }
            environment.merge(overlay) { _, new in new }
            if let result = try? await runner.run(
                executable, arguments: provider.authStatusArguments, currentDirectory: nil, environment: environment,
                timeout: Self.authStatusTimeout
            ) {
                switch authStatus(of: result) {
                case let .signedIn(identity): return identity
                case .signedOut: return nil
                case .unreadable: break
                }
            }
        }
        return provider.identity(fromConfigDirectory: await store.configDirectory(id))
    }

    private func publish() async {
        let listing = await store.listing()
        await state.setAccounts(listing.accounts, defaultAccountIDs: listing.defaultAccountIDs, revision: listing.revision)
    }

    // MARK: Browser sign-in

    /// Starts `id`'s browser sign-in through its provider's runner and returns the link to open (`invalidRequest` for a
    /// provider with none; an unknown id goes to the accounts provider's, which refuses it). With `isNewAccount` (the client created the
    /// account for this sign-in) the account is removed if the sign-in fails, is cancelled or `connection` ends first,
    /// but only while it has never signed in and no session uses it. Success refreshes the account, then publishes
    /// `account.loginResult(ok: true)`; a failure publishes the CLI's message. Cancelling, replacing, removing the
    /// account and shutdown publish nothing. `loopback`: the requester runs on this Mac (a local connection or none), so
    /// the runner may hand out a link that finishes through the CLI's own loopback listener. Required (no default), so
    /// no caller hands a remote requester a loopback link by leaving it out.
    func login(_ id: AccountID, isNewAccount: Bool, connection: UUID?, loopback: Bool) async throws -> String {
        let runner = try await loginRunner(for: id)
        let removable = await mayRemoveAfterLogin(id, isNewAccount: isNewAccount)
        do {
            return try await runner.start(
                account: id, owner: removable ? connection : nil, loopback: loopback,
                onNeedsCode: { [weak self] in
                    await self?.notify(.accountLoginNeedsCode(AccountTarget(accountID: id)))
                },
                onEnd: { [weak self] end in await self?.loginEnded(id, end, removable: removable) }
            )
        } catch let interrupted as AccountLoginInterrupted {
            if removable, interrupted.end.removesNewAccount { await removeAfterLogin(id) }
            throw interrupted.end.interruption
        } catch {
            if removable { await removeAfterLogin(id) }
            throw error
        }
    }

    func submitLoginCode(_ id: AccountID, code: String) async throws {
        try await loginRunner(for: id).submitCode(id, code: code)
    }

    /// Stops `id`'s sign-in, if one runs. Never logs the account out.
    func cancelLogin(_ id: AccountID) async {
        await cancelLogins(id, because: .cancelled)
    }

    /// A client's connection ended: the sign-ins of the new accounts it was adding stop (and the accounts go).
    func connectionEnded(_ connection: UUID) async {
        await withTaskGroup(of: Void.self) { group in
            for runner in logins.values { group.addTask { await runner.connectionEnded(connection) } }
        }
    }

    /// Before the server drains (`Daemon.stop`): connections ending from here on don't stop sign-ins.
    func beginShutdown() async {
        shuttingDown = true
        systemRefresh?.cancel()
        for runner in logins.values { await runner.beginShutdown() }
    }

    func shutdown() async {
        systemRefresh?.cancel()
        await systemRefresh?.value
        await withTaskGroup(of: Void.self) { group in
            for runner in logins.values { group.addTask { await runner.shutdown() } }
        }
    }

    /// The provider `id` belongs to: a System id's (plain `default` = the accounts provider's), else the stored
    /// account's; an id the store doesn't have goes to the accounts provider (whose runner refuses it).
    private func owner(of id: AccountID) async -> ProviderID {
        if Account.isSystem(id) { return Account.systemProvider(of: id) ?? provider.id }
        return await store.account(id).map { ProviderID(rawValue: $0.provider) } ?? provider.id
    }

    /// The runner for `id`'s provider (`owner(of:)`).
    private func loginRunner(for id: AccountID) async throws -> any AccountLoginRunning {
        let owner = await owner(of: id)
        guard let runner = logins[owner] else {
            throw ProtocolError(code: .invalidRequest, message: "Percolator can't sign in \(owner.rawValue) accounts.")
        }
        return runner
    }

    /// Ends `id`'s sign-in in every runner: account ids are one namespace, and a removed account's provider is gone.
    private func cancelLogins(_ id: AccountID, because end: AccountLoginEnd) async {
        await withTaskGroup(of: Void.self) { group in
            for runner in logins.values { group.addTask { await runner.cancel(id, because: end) } }
        }
    }

    /// Whether any runner has a sign-in running or starting for `id`.
    private func loginActive(_ id: AccountID) async -> Bool {
        var active = false
        for runner in logins.values where !active { active = await runner.isActive(id) }
        return active
    }

    /// Whether a sign-in that doesn't finish may take `id` with it: the client says it created the account for this
    /// sign-in, and the account looks it (never signed in, no session pins it).
    private func mayRemoveAfterLogin(_ id: AccountID, isNewAccount: Bool) async -> Bool {
        guard isNewAccount else { return false }
        return await looksNew(id)
    }

    /// The account exists, has never signed in and no session pins it.
    private func looksNew(_ id: AccountID) async -> Bool {
        guard let account = await store.account(id), account.email == nil else { return false }
        return await !state.snapshot.sessions.contains { $0.ownedAgents.contains { $0.accountID == id } }
    }

    private func loginEnded(_ id: AccountID, _ end: AccountLoginEnd, removable: Bool) async {
        switch end {
        case .succeeded:
            // A refresh that finds no identity still reports success: the CLI signed in. An account removed meanwhile
            // has nothing left to report on.
            _ = try? await refresh(id)
            let exists = Account.isSystem(id) ? true : await store.account(id) != nil
            guard exists else { return }
            await notify(.accountLoginResult(AccountLoginResult(accountID: id, ok: true)))
            await onSignedIn?(id, await owner(of: id))
        case let .failed(message):
            if removable { await removeAfterLogin(id) }
            await notify(.accountLoginResult(AccountLoginResult(accountID: id, ok: false, error: message)))
        case .cancelled, .connectionLost:
            if removable { await removeAfterLogin(id) }
        case .replaced, .accountRemoved, .shutdown:
            break
        }
    }

    /// Removes a new account whose sign-in didn't finish, checked again now: since the sign-in started, a session may
    /// have pinned it or it may have signed in, and another sign-in for it may be running or starting (a start that
    /// couldn't launch leaves an older one running). Any of those keeps it. Someone else removing it first is fine.
    private func removeAfterLogin(_ id: AccountID) async {
        guard await looksNew(id), await !loginActive(id) else { return }
        do {
            try await remove(id, force: true)
        } catch let error as ProtocolError where error.code == .notFound {
            return
        } catch {
            let reason = error.localizedDescription
            Self.logger.error("Couldn't remove account \(id, privacy: .public) after its sign-in: \(reason, privacy: .public)")
        }
    }

    private func notify(_ event: Event) async {
        await state.publishNotice(event)
    }
}

/// How a provider other than the accounts provider reads its accounts' identity: the provider (its `readIdentity`) and
/// what resolves its binary and agent environment for each read.
struct AccountIdentitySource: Sendable {
    let provider: any AgentProvider
    let launch: AccountLoginLaunch
}
