import Foundation
import os
import PercolatorProtocol

/// The `account.*` requests: changes the registry (`AccountStore`), mirrors it for clients (`StateStore.setAccounts`,
/// which publishes the `accounts` event), signs accounts in through the browser (`AccountLoginService`) and reads who an
/// account is signed in as (`refresh`, also run when a sign-in succeeds).
actor AccountService {
    /// Finds `claude` (global config's `claude.binaryPath`, else the shell's `PATH`); nil if it can't.
    typealias BinaryResolver = @Sendable () async -> URL?

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "accounts")

    private let store: AccountStore
    private let state: StateStore
    /// Owns the per-account usage a removed account takes with it.
    private let hostCache: HostCacheStore?
    private let sessions: SessionManager
    private let logins: AccountLoginService
    /// Reads an account's identity (`claude auth status`) on refresh.
    private let runner: any CommandRunning
    private let binary: BinaryResolver
    /// The shell environment `claude auth status` runs in, under the account's variables.
    private let environment: @Sendable () async -> [String: String]
    /// Whose CLI reads an account's identity: the accounts' provider.
    private let provider: any AgentProvider
    /// Told when an account's sign-in succeeded (after its refresh): the daemon probes it for its catalog and plan.
    private let onSignedIn: (@Sendable (AccountID) async -> Void)?
    /// The providers that get a System account (the person's own login), in the order they are listed.
    private let systemProviders: [ProviderID]
    private var systemAccounts: [Account] = []
    /// Whether a System account's sign-in state is ever read (the executable: `SystemStatusSwitch`); off, a test daemon
    /// never starts that `claude`, not even for an `account.refresh`.
    private let readsSystemStatus: Bool
    /// The startup read of the System accounts' sign-in state, cancelled (and its `claude` killed) at shutdown.
    private var systemRefresh: Task<Void, Never>?

    init(
        store: AccountStore, state: StateStore, sessions: SessionManager, logins: AccountLoginService,
        runner: any CommandRunning = ProcessRunner(), binary: @escaping BinaryResolver,
        environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
        hostCache: HostCacheStore? = nil, onSignedIn: (@Sendable (AccountID) async -> Void)? = nil,
        provider: any AgentProvider = AgentProviders.accountsProvider, systemProviders: [ProviderID]? = nil,
        readsSystemStatus: Bool = true
    ) {
        self.readsSystemStatus = readsSystemStatus
        self.systemProviders = systemProviders ?? [provider.id]
        self.provider = provider
        self.hostCache = hostCache
        self.onSignedIn = onSignedIn
        self.store = store
        self.state = state
        self.sessions = sessions
        self.logins = logins
        self.runner = runner
        self.binary = binary
        self.environment = environment
    }

    func list() async -> [Account] { systemAccounts + (await store.list()) }

    // MARK: System accounts

    private static let systemLabel = "System"

    /// Rereads every System account and publishes the list. Only the accounts provider has a status reader; the others
    /// are listed without a sign-in state. A read that fails keeps what was known; an explicit "signed out" clears it.
    /// Never writes to the person's own login directory.
    func refreshSystemAccounts(readStatus: Bool = true, silently: Bool = false) async {
        var next: [Account] = []
        for id in systemProviders {
            let systemID = Account.systemID(for: id)
            var account = systemAccounts.first { $0.id == systemID } ?? Account(
                id: systemID, provider: id.rawValue, label: Self.systemLabel, createdAt: Date(timeIntervalSince1970: 0))
            if readStatus, readsSystemStatus, id == provider.id {
                switch await readSystemStatus() {
                case let .signedIn(identity):
                    account.email = identity.email
                    account.orgName = identity.orgName
                    account.subscriptionType = identity.subscriptionType
                    account.needsReauth = false
                case .signedOut:
                    // Shown as "Signed out" (the same flag a named account's expired login sets).
                    account.email = nil
                    account.orgName = nil
                    account.subscriptionType = nil
                    account.needsReauth = true
                case .unreadable: break
                }
            }
            next.append(account)
        }
        systemAccounts = next
        if silently { await state.restoreSystemAccounts(next) } else { await state.setSystemAccounts(next) }
    }

    /// Reads the System accounts' sign-in state in the background (`Daemon.start`), after they were listed.
    func startSystemRefresh() {
        systemRefresh = Task { [weak self] in await self?.refreshSystemAccounts() }
    }

    private func readSystemStatus() async -> AccountAuthStatus {
        guard !provider.authStatusArguments.isEmpty, let executable = await binary() else { return .unreadable }
        var environment = await self.environment()
        for name in provider.strippedVariables { environment[name] = nil }
        guard let result = try? await runner.run(
            executable, arguments: provider.authStatusArguments, currentDirectory: nil, environment: environment,
            timeout: Self.authStatusTimeout
        ), result.status == 0 else { return .unreadable }
        return provider.authStatus(Data(result.stdout.utf8))
    }

    private func refuseSystem(_ id: AccountID) throws {
        guard Account.isSystem(id) else { return }
        let name = (Account.systemProvider(of: id) ?? .claude).rawValue.capitalized
        throw ProtocolError(code: .invalidRequest, message: "System is your own \(name) login; Percolator doesn't change it.")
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

    /// Refused with `accountInUse` while non-archived sessions pin the account, unless `force`: those pins then dangle
    /// (their prompts fail with `accountUnavailable` until re-pinned) and their agents are stopped. Either way, projects
    /// defaulting to it go back to inheriting the global default (`SessionManager.releaseAccount`), the global default
    /// goes back to Default if it was this account (`AccountStore.remove`), and its sign-in stops.
    func remove(_ id: AccountID, force: Bool) async throws {
        try refuseSystem(id)
        if !force {
            let pinned = await state.snapshot.sessions.filter { $0.status != .archived && $0.accountID == id }.count
            if pinned > 0 {
                let what = pinned == 1 ? "1 session uses" : "\(pinned) sessions use"
                throw ProtocolError(code: .accountInUse, message: "\(what) this account")
            }
        }
        // Out of the registry first, so a prompt racing the cleanup below fails instead of relaunching under it.
        try await store.remove(id)
        await publish()
        await sessions.releaseAccount(id)
        // After the agents are released and the registry no longer knows the account, so a late report is ignored.
        if let hostCache { await hostCache.removeUsage(account: id) } else { await state.removeUsage(account: id) }
        await logins.cancel(id, because: .accountRemoved)
    }

    /// Reads who the account is signed in as and stores it: `claude auth status --json` under the account's variables,
    /// else (the command is missing, fails, times out or prints something unparsable) the `oauthAccount` in its config
    /// directory's `.claude.json`. A successful read clears `needsReauth`. An explicit `"loggedIn": false` is final (the
    /// config file may hold a stale login), and like an unreadable identity leaves the stored account as it was.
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
        guard let identity = await readIdentity(id) else { return account }
        let updated = try await store.update(id) { account in
            account.email = identity.email
            account.orgName = identity.orgName
            account.subscriptionType = identity.subscriptionType
            account.needsReauth = false
        }
        await publish()
        return updated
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
            ), result.status == 0 {
                switch provider.authStatus(Data(result.stdout.utf8)) {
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

    /// Starts `id`'s browser sign-in and returns Claude's sign-in link. With `isNewAccount` (the client created the
    /// account for this sign-in) the account is removed if the sign-in fails, is cancelled or `connection` ends first,
    /// but only while it has never signed in and no session uses it. Success refreshes the account, then publishes
    /// `account.loginResult(ok: true)`; a failure publishes the CLI's message. Cancelling, replacing, removing the
    /// account and shutdown publish nothing.
    func login(_ id: AccountID, isNewAccount: Bool, connection: UUID?) async throws -> String {
        try refuseSystem(id)
        let removable = await mayRemoveAfterLogin(id, isNewAccount: isNewAccount)
        do {
            return try await logins.start(
                account: id, owner: removable ? connection : nil,
                onNeedsCode: { [weak self] in
                    await self?.notify(.accountLoginNeedsCode(AccountTarget(accountID: id)))
                },
                onEnd: { [weak self] end in await self?.loginEnded(id, end, removable: removable) }
            )
        } catch let interrupted as AccountLoginService.Interrupted {
            if removable, interrupted.end.removesNewAccount { await removeAfterLogin(id) }
            throw interrupted.end.interruption
        } catch {
            if removable { await removeAfterLogin(id) }
            throw error
        }
    }

    func submitLoginCode(_ id: AccountID, code: String) async throws {
        try refuseSystem(id)
        try await logins.submitCode(id, code: code)
    }

    /// Stops `id`'s sign-in, if one runs. Never runs `claude auth logout`.
    func cancelLogin(_ id: AccountID) async {
        await logins.cancel(id)
    }

    /// A client's connection ended: the sign-ins of the new accounts it was adding stop (and the accounts go).
    func connectionEnded(_ connection: UUID) async {
        await logins.connectionEnded(connection)
    }

    /// Before the server drains (`Daemon.stop`): connections ending from here on don't stop sign-ins.
    func beginShutdown() async {
        systemRefresh?.cancel()
        await logins.beginShutdown()
    }

    func shutdown() async {
        systemRefresh?.cancel()
        await systemRefresh?.value
        await logins.shutdown()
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
        return await !state.snapshot.sessions.contains { $0.accountID == id }
    }

    private func loginEnded(_ id: AccountID, _ end: AccountLoginService.End, removable: Bool) async {
        switch end {
        case .succeeded:
            // A refresh that finds no identity still reports success: the CLI signed in. An account removed meanwhile
            // has nothing left to report on.
            _ = try? await refresh(id)
            guard await store.account(id) != nil else { return }
            await notify(.accountLoginResult(AccountLoginResult(accountID: id, ok: true)))
            await onSignedIn?(id)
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
        guard await looksNew(id), await !logins.isActive(id) else { return }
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
