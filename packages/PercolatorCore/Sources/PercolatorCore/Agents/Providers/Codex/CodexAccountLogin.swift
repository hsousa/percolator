import Foundation
import PercolatorProtocol
import Synchronization

/// Signs a Codex account in with ChatGPT through the browser (#225): starts `codex app-server --listen stdio://` under
/// the account's `CODEX_HOME` (`CodexProvider.accountOverlay`, which recreates a deleted directory) in `directory` (the
/// home directory), sends `account/login/start {type: chatgpt}` and hands the `authUrl` back. Codex then listens on its
/// loopback port for the browser's redirect and reports `account/login/completed {success, error?, loginId?}` (one naming
/// another login is ignored; one without a `loginId` counts). Nothing is ever pasted: `onNeedsCode` is never called and
/// `submitCode` is refused.
///
/// Same contract as Claude's runner (`AccountLoginRunning`): one login per account (a newer `start` replaces the running
/// one once its own app-server is up and initialized; one that can't start leaves it alone, and one still resolving or
/// starting is replaced at once), in memory only, `onEnd` exactly once after the link, `lifetime` from the link. Every
/// stop after the link first sends `account/login/cancel {loginId}` (bounded by `cancelTimeout`, answer unread), then
/// closes the app-server (SIGTERM, then SIGKILL of its group); a completed login is closed without a cancel.
actor CodexAccountLogin: AccountLoginRunning {
    typealias BinaryResolver = @Sendable () async -> URL?

    static let arguments = ["app-server", "--listen", "stdio://"]
    /// How long the app-server may take to answer `initialize` and `account/login/start`.
    static let requestTimeout: Duration = .seconds(20)
    /// How long a login may wait for the browser before it is ended as failed.
    static let lifetime: Duration = .seconds(15 * 60)
    /// How long a stop waits for Codex to answer `account/login/cancel` before it closes the app-server anyway.
    static let cancelTimeout: Duration = .seconds(2)

    static let timedOutMessage = "The sign-in wasn't finished in time; try again."
    static let exitedMessage = "codex exited before the sign-in finished."
    static let exitedBeforeLinkMessage = "codex exited before it handed out a sign-in link."
    static let noLinkInTimeMessage = "Codex didn't hand out a sign-in link in time."
    static let unfinishedMessage = "Codex couldn't finish the sign-in."

    /// What a login's watch reads, in arrival order (a completion that came before the link waits here).
    private enum Signal: Sendable {
        case completed(JSONValue)
        case exited
        case expired
    }

    private struct Login: Sendable {
        let token: UUID
        let server: CodexAppServer
        /// The connection whose end cancels this login (a new account's); nil when none does.
        let owner: UUID?
        let onEnd: @Sendable (AccountLoginEnd) async -> Void
        let signals: AsyncStream<Signal>.Continuation
        /// Codex's id for the login, set once the link is out.
        var loginID: String?
        var expiry: Task<Void, Never>?
        var hasURL: Bool { loginID != nil }
    }

    /// A `start` still resolving its account, binary and environment, or starting its app-server (`opening`).
    private struct Pending: Sendable {
        let token: UUID
        let owner: UUID?
        var opening: Opening?
    }

    /// A start's app-server being spawned and initialized: whatever ends the start cancels the open and waits on
    /// `finished`, which the start signals once that server is closed again (or registered as the login's).
    private final class Opening: Sendable {
        private struct State {
            var task: Task<CodexAppServer?, Never>?
            var cancelled = false
            var finished = false
            var waiters: [CheckedContinuation<Void, Never>] = []
        }

        private let state = Mutex(State())

        /// Runs `open` as this opening's task (cancelled at once if the opening already was) and returns its server.
        func run(_ open: @escaping @Sendable () async -> CodexAppServer?) async -> CodexAppServer? {
            let task = Task { await open() }
            let cancelNow = state.withLock { state -> Bool in
                state.task = task
                return state.cancelled
            }
            if cancelNow { task.cancel() }
            return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        }

        func cancel() {
            let task = state.withLock { state -> Task<CodexAppServer?, Never>? in
                state.cancelled = true
                return state.task
            }
            task?.cancel()
        }

        func finish() {
            let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.finished = true
                defer { state.waiters = [] }
                return state.waiters
            }
            waiters.forEach { $0.resume() }
        }

        func wait() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let done = state.withLock { state -> Bool in
                    if state.finished { return true }
                    state.waiters.append(continuation)
                    return false
                }
                if done { continuation.resume() }
            }
        }
    }

    private let store: AccountStore
    private let provider: CodexProvider
    private let launch: AccountLoginLaunch
    private let directory: URL
    private let registry: ProcessGroupRegistry
    private let requestTimeout: Duration
    private let startTimeout: Duration
    private let lifetime: Duration
    private let cancelTimeout: Duration
    private var logins: [AccountID: Login] = [:]
    private var pending: [AccountID: Pending] = [:]
    /// Why a login that hadn't handed out its link was ended, for its `start` to throw.
    private var interruptions: [UUID: AccountLoginEnd] = [:]
    private var shuttingDown = false

    /// `launch` resolves the binary and the environment (the account overlay goes on top) once per start.
    init(
        store: AccountStore, provider: CodexProvider = CodexProvider(), launch: @escaping AccountLoginLaunch,
        directory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), registry: ProcessGroupRegistry = .shared,
        requestTimeout: Duration = CodexAccountLogin.requestTimeout, startTimeout: Duration? = nil,
        lifetime: Duration = CodexAccountLogin.lifetime, cancelTimeout: Duration = CodexAccountLogin.cancelTimeout
    ) {
        self.store = store
        self.provider = provider
        self.launch = launch
        self.directory = directory
        self.registry = registry
        self.requestTimeout = requestTimeout
        self.startTimeout = startTimeout ?? requestTimeout
        self.lifetime = lifetime
        self.cancelTimeout = cancelTimeout
    }

    init(
        store: AccountStore, binary: @escaping BinaryResolver, environment: @escaping @Sendable () async -> [String: String],
        directory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), registry: ProcessGroupRegistry = .shared,
        requestTimeout: Duration = CodexAccountLogin.requestTimeout, startTimeout: Duration? = nil,
        lifetime: Duration = CodexAccountLogin.lifetime, cancelTimeout: Duration = CodexAccountLogin.cancelTimeout
    ) {
        self.init(
            store: store, launch: { (await binary(), await environment()) }, directory: directory, registry: registry,
            requestTimeout: requestTimeout, startTimeout: startTimeout, lifetime: lifetime, cancelTimeout: cancelTimeout
        )
    }

    /// The login's environment: the shell's with the account's `CODEX_HOME` on top.
    static func environment(base: [String: String], overlay: [String: String]) -> [String: String] {
        base.merging(overlay) { _, new in new }
    }

    func isRunning(_ account: AccountID) -> Bool { logins[account] != nil }

    func isActive(_ account: AccountID) -> Bool { logins[account] != nil || pending[account] != nil }

    /// Starts `account`'s ChatGPT sign-in and returns Codex's `authUrl`. `invalidRequest` for a System account,
    /// `accountUnavailable` for an unknown or non-Codex account, `launchFailed` when codex is missing (naming
    /// `codex.binaryPath`), its app-server can't start or initialize, exits before the link, refuses (Codex's message),
    /// answers something unreadable or nothing within `requestTimeout`. `loopback` is ignored: Codex hands out one link
    /// (its app-server's own redirect).
    func start(
        account: AccountID, owner: UUID?, loopback: Bool,
        onNeedsCode: @escaping @Sendable () async -> Void, onEnd: @escaping @Sendable (AccountLoginEnd) async -> Void
    ) async throws -> String {
        guard !Account.isSystem(account) else {
            throw ProtocolError(code: .invalidRequest, message: "System is your own Codex login; sign it in with codex itself.")
        }
        guard !shuttingDown else { throw AccountLoginInterrupted(end: .shutdown) }
        let token = UUID()
        let replaced = pending[account]
        if let replaced { interruptions[replaced.token] = .replaced }
        pending[account] = Pending(token: token, owner: owner)
        defer {
            if pending[account]?.token == token { pending[account] = nil }
            interruptions[token] = nil
        }
        // A start this one replaced while its app-server was starting is gone before this one goes on.
        if let opening = replaced?.opening {
            opening.cancel()
            await opening.wait()
        }
        let overlay = try await provider.accountOverlay(for: account, store: store)
        let (executable, base) = await launch()
        try checkStillWanted(account, token)
        guard let executable else { throw ProtocolError(code: .launchFailed, message: provider.missingBinaryMessage) }

        let (signals, continuation) = AsyncStream<Signal>.makeStream()
        let configuration = ProcessConfiguration(
            executable: executable, arguments: Self.arguments,
            environment: Self.environment(base: base, overlay: overlay), currentDirectory: directory
        )
        let opening = Opening()
        pending[account]?.opening = opening
        let server: CodexAppServer
        do {
            server = try await open(configuration, account: account, token: token, opening: opening, continuation: continuation)
        } catch {
            continuation.finish()
            opening.finish()
            throw error
        }
        // Nothing suspends from here until the new login is registered, so concurrent starts for one account replace
        // each other in order and exactly one is left.
        pending[account] = nil
        let previous = take(account, because: .replaced)
        logins[account] = Login(token: token, server: server, owner: owner, onEnd: onEnd, signals: continuation)
        Task.detached { [process = server.process] in
            _ = await process.waitForExit()
            continuation.yield(.exited)
        }
        opening.finish()
        if let previous { await finish(previous, .replaced) }
        return try await requestLink(account: account, token: token, server: server, signals: signals)
    }

    /// Codex has no code to paste: always `invalidRequest`.
    func submitCode(_ account: AccountID, code: String) throws {
        throw ProtocolError(code: .invalidRequest, message: "Codex signs in through the browser; there's no code to paste.")
    }

    /// Ends `account`'s login as `end` (`account/login/cancel` once its link is out, then the app-server is closed). A
    /// start still resolving or starting throws `AccountLoginInterrupted(end)` without going further. Returns whether a
    /// login was running or starting.
    @discardableResult
    func cancel(_ account: AccountID, because end: AccountLoginEnd = .cancelled) async -> Bool {
        let wasPending = await interruptPending(account, end)
        guard let login = take(account, because: end) else { return wasPending }
        await finish(login, end)
        return true
    }

    func connectionEnded(_ connection: UUID) async {
        guard !shuttingDown else { return }
        let starting = pending.filter { $0.value.owner == connection }.keys.compactMap { interruptOpening($0, .connectionLost) }
        let owned = logins.filter { $0.value.owner == connection }.keys.compactMap { take($0, because: .connectionLost) }
        await withTaskGroup(of: Void.self) { group in
            for opening in starting { group.addTask { await opening?.wait() } }
            for login in owned { group.addTask { await self.finish(login, .connectionLost) } }
        }
    }

    func beginShutdown() {
        shuttingDown = true
    }

    func shutdown() async {
        shuttingDown = true
        let starting = Array(pending.keys).compactMap { interruptOpening($0, .shutdown) }
        let all = Array(logins.keys).compactMap { take($0, because: .shutdown) }
        await withTaskGroup(of: Void.self) { group in
            for opening in starting { group.addTask { await opening?.wait() } }
            for login in all { group.addTask { await self.finish(login, .shutdown) } }
        }
    }

    // MARK: Private

    /// Throws why this start was ended while it resolved or its app-server started (a cancel, the account's removal, its
    /// connection, a newer start, shutdown), or `.connectionLost` when the request's task was cancelled.
    private func checkStillWanted(_ account: AccountID, _ token: UUID) throws {
        guard pending[account]?.token == token else { throw AccountLoginInterrupted(end: interruptions[token] ?? .cancelled) }
        guard !shuttingDown else { throw AccountLoginInterrupted(end: .shutdown) }
        guard !Task.isCancelled else { throw AccountLoginInterrupted(end: .connectionLost) }
    }

    /// `account/login/start`, then the link, or why there is none. A cancelled request was abandoned by its connection,
    /// so it ends as `.connectionLost` (`.shutdown` once shutdown has begun).
    private func requestLink(account: AccountID, token: UUID, server: CodexAppServer, signals: AsyncStream<Signal>) async throws -> String {
        let outcome: Result<CodexLoginStart, ProviderFailure>
        do {
            outcome = .success(try await CodexAccountClient(server: server).startChatGPTLogin(timeout: startTimeout))
        } catch {
            outcome = .failure(error)
        }
        guard let login = logins[account], login.token == token else {
            throw AccountLoginInterrupted(end: interruptions[token] ?? .cancelled)
        }
        switch outcome {
        case let .success(started):
            let expiry = Task { [lifetime, continuation = login.signals] in
                do { try await Task.sleep(for: lifetime) } catch { return }
                continuation.yield(.expired)
            }
            logins[account]?.loginID = started.loginID
            logins[account]?.expiry = expiry
            Task { await self.watch(account: account, token: token, signals: signals) }
            return started.authURL
        case let .failure(failure):
            // Read before the stop below closes the server (which then counts as exited).
            let message = server.hasExited ? Self.exitedBeforeLinkMessage : failure.timedOut ? Self.noLinkInTimeMessage : failure.message
            logins[account] = nil
            await stop(login, cancelling: nil)
            if Task.isCancelled { throw AccountLoginInterrupted(end: shuttingDown ? .shutdown : .connectionLost) }
            throw ProtocolError(code: .launchFailed, message: message)
        }
    }

    /// After the link: how the login ends (Codex reports it completed, exits, or `lifetime` runs out).
    private func watch(account: AccountID, token: UUID, signals: AsyncStream<Signal>) async {
        for await signal in signals {
            guard let login = logins[account], login.token == token else { return }
            switch signal {
            case let .completed(params):
                if let id = params["loginId"]?.stringValue, id != login.loginID { continue }
                logins[account] = nil
                await stop(login, cancelling: nil)
                await login.onEnd(Self.end(of: params))
                return
            case .exited:
                logins[account] = nil
                await stop(login, cancelling: nil)
                await login.onEnd(.failed(Self.exitedMessage))
                return
            case .expired:
                logins[account] = nil
                await finish(login, .failed(Self.timedOutMessage))
                return
            }
        }
    }

    /// `account/login/completed`'s outcome: `success: true` signs in; anything else fails with Codex's `error`.
    static func end(of params: JSONValue) -> AccountLoginEnd {
        if params["success"]?.boolValue == true { return .succeeded }
        let message = params["error"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .failed(message.isEmpty ? unfinishedMessage : message)
    }

    /// Takes `account`'s login out of `logins` and, if its `start` is still waiting for the link, records `end` for it to
    /// throw, in one step.
    private func take(_ account: AccountID, because end: AccountLoginEnd) -> Login? {
        guard let login = logins.removeValue(forKey: account) else { return nil }
        if !login.hasURL { interruptions[login.token] = end }
        return login
    }

    /// Ends a login already taken out of `logins`: cancels it with Codex if its link was out, closes the app-server, then
    /// `onEnd(end)` if the link was out.
    private func finish(_ login: Login, _ end: AccountLoginEnd) async {
        await stop(login, cancelling: login.loginID)
        if login.hasURL { await login.onEnd(end) }
    }

    /// Takes `account`'s pending start out, recording `end` for it to throw, and once its app-server is gone again
    /// returns. Returns whether one was pending.
    private func interruptPending(_ account: AccountID, _ end: AccountLoginEnd) async -> Bool {
        guard let opening = interruptOpening(account, end) else { return false }
        await opening?.wait()
        return true
    }

    /// Takes `account`'s pending start out, recording `end` for it to throw and cancelling its app-server's start; nil
    /// when none was pending, else the opening to wait on (nil inside while it still resolves: nothing spawned yet).
    private func interruptOpening(_ account: AccountID, _ end: AccountLoginEnd) -> Opening?? {
        guard let waiting = pending.removeValue(forKey: account) else { return nil }
        interruptions[waiting.token] = end
        waiting.opening?.cancel()
        return .some(waiting.opening)
    }

    /// Spawns and initializes the app-server for this start; throws (with nothing left running) when it can't, or when
    /// the start was ended meanwhile (`opening` cancelled it, or the request's task was cancelled).
    private func open(
        _ configuration: ProcessConfiguration, account: AccountID, token: UUID, opening: Opening,
        continuation: AsyncStream<Signal>.Continuation
    ) async throws -> CodexAppServer {
        let timeout = requestTimeout, registry = registry
        let server = await opening.run {
            await CodexAppServer.open(configuration, timeout: timeout, registry: registry, onNotification: { method, params in
                if method == CodexWire.accountLoginCompleted { continuation.yield(.completed(params)) }
            })
        }
        guard let server else {
            try checkStillWanted(account, token)
            throw ProtocolError(code: .launchFailed, message: "\(configuration.executable.lastPathComponent) didn't start its app-server.")
        }
        do {
            try checkStillWanted(account, token)
        } catch {
            await Task { await server.close() }.value
            throw error
        }
        return server
    }

    /// Every stop goes through here, in a task of its own: a cancelled caller (an abandoned request) would otherwise cut
    /// the cancel request and `terminate`'s grace short.
    private func stop(_ login: Login, cancelling loginID: String?) async {
        login.expiry?.cancel()
        login.signals.finish()
        let timeout = cancelTimeout
        await Task { await Self.close(login.server, cancelling: loginID, timeout: timeout) }.value
    }

    private static func close(_ server: CodexAppServer, cancelling loginID: String?, timeout: Duration) async {
        if let loginID {
            _ = await server.send(CodexWire.accountLoginCancel, params: CodexAccountClient.cancelParams(loginID: loginID), timeout: timeout)
        }
        await server.close()
    }
}
