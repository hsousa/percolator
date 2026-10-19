import Foundation
import PercolatorProtocol

/// The `account.*` requests: changes the registry (`AccountStore`), mirrors it for clients (`StateStore.setAccounts`,
/// which publishes the `accounts` event), opens login terminals (`TerminalSupervisor.openLogin`) and reads who an account
/// is signed in as (`refresh`, also run when its login terminal exits).
actor AccountService {
    /// Finds `claude` for a login terminal (global config's `claude.binaryPath`, else the shell's `PATH`); nil if it can't.
    typealias BinaryResolver = @Sendable () async -> URL?

    private let store: AccountStore
    private let state: StateStore
    private let terminals: TerminalSupervisor
    private let sessions: SessionManager
    /// Reads an account's identity (`claude auth status`) on refresh.
    private let runner: any CommandRunning
    private let binary: BinaryResolver
    /// The shell environment `claude auth status` runs in, under the account's variables.
    private let environment: @Sendable () async -> [String: String]
    private let hostID: HostID

    init(
        store: AccountStore, state: StateStore, terminals: TerminalSupervisor, sessions: SessionManager,
        runner: any CommandRunning = ProcessRunner(), binary: @escaping BinaryResolver,
        environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment }, hostID: HostID
    ) {
        self.store = store
        self.state = state
        self.terminals = terminals
        self.sessions = sessions
        self.runner = runner
        self.binary = binary
        self.environment = environment
        self.hostID = hostID
    }

    func list() async -> [Account] { await store.list() }

    func create(label: String) async throws -> Account {
        let account = try await store.create(label: label)
        await publish()
        return account
    }

    func rename(_ id: AccountID, label: String) async throws -> Account {
        let account = try await store.rename(id, label: label)
        await publish()
        return account
    }

    /// Refused with `accountInUse` while non-archived sessions pin the account, unless `force`: those pins then dangle
    /// (their prompts fail with `accountUnavailable` until re-pinned) and their agents are stopped. Either way, projects
    /// defaulting to it fall back to Default (`SessionManager.releaseAccount`) and its login terminals close.
    func remove(_ id: AccountID, force: Bool) async throws {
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
        await terminals.closeLogins(of: id)
    }

    /// A terminal running `claude` under the account's variables, where the person signs in with `/login`. It belongs to
    /// no session and isn't restored after a restart (see `TerminalSupervisor.openLogin`); it starts in the home directory.
    /// It replaces the account's previous login terminal and closes itself after `TerminalSupervisor.loginLifetime`. Its
    /// exit (on its own or closed) refreshes the account, so clients needn't.
    func loginTerminal(_ id: AccountID, cols: UInt16, rows: UInt16) async throws -> TerminalInfo {
        let overlay = try await AccountEnvironment.overlay(for: id, store: store)
        let label = id == Account.defaultID ? "Default" : await store.account(id)?.label ?? id
        guard let executable = await binary() else {
            throw ProtocolError(code: .launchFailed, message: "Can't find claude; set claude.binaryPath in ~/.percolator/config.json")
        }
        let program = TerminalProgram(executable: executable, arguments: [], accountOverlay: overlay)
        // Off the terminal's exit path: the read runs `claude auth status`, which can take seconds.
        return try await terminals.openLogin(
            account: id, program: program, name: "Claude login (\(label))", directory: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
            cols: cols, rows: rows, host: hostID, onExit: { [weak self] in _ = try? await self?.refresh(id) }
        )
    }

    /// Reads who the account is signed in as and stores it: `claude auth status --json` under the account's variables,
    /// else (the command is missing, fails, times out or prints something unparsable) the `oauthAccount` in its config
    /// directory's `.claude.json`. A successful read clears `needsReauth`. An explicit `"loggedIn": false` is final (the
    /// config file may hold a stale login), and like an unreadable identity leaves the stored account as it was.
    /// `invalidRequest` for Default (never stored, nothing to refresh), `notFound` for an unknown id.
    @discardableResult
    func refresh(_ id: AccountID) async throws -> Account {
        guard id != Account.defaultID else {
            throw ProtocolError(code: .invalidRequest, message: "Default is your own Claude login; Percolator doesn't store or refresh it.")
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
        guard let overlay = try? await AccountEnvironment.overlay(for: id, store: store) else { return nil }
        if let executable = await binary() {
            var environment = await self.environment()
            for name in ClaudeLaunch.strippedVariables { environment[name] = nil }
            environment.merge(overlay) { _, new in new }
            if let result = try? await runner.run(
                executable, arguments: ["auth", "status", "--json"], currentDirectory: nil, environment: environment,
                timeout: Self.authStatusTimeout
            ), result.status == 0 {
                switch AccountIdentityReader.authStatus(Data(result.stdout.utf8)) {
                case let .signedIn(identity): return identity
                case .signedOut: return nil
                case .unreadable: break
                }
            }
        }
        return AccountIdentityReader.fromConfigFile(await store.configDirectory(id))
    }

    private func publish() async {
        let listing = await store.listing()
        await state.setAccounts(listing.accounts, revision: listing.revision)
    }
}
