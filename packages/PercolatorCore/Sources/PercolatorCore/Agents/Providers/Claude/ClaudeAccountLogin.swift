import Foundation
import PercolatorProtocol

/// What `claude auth login` has printed so far (its stdout and stderr tails, terminal escapes stripped), read for the
/// sign-in link, the paste prompt and the lines an error message quotes. Without a terminal the real CLI prints the link
/// on one line and then, at once and without a newline, `Paste code here if prompted > `: the browser shows a code the
/// person pastes (the manual-code flow); a loopback finish is never assumed.
struct LoginOutput: Equatable, Sendable {
    /// stdout, then stderr.
    let text: String
    private let streams: [String]
    /// Whether both streams are complete (the CLI exited and they drained).
    private let ended: Bool

    /// `ended`: the streams are complete, so a link at the very end of one is whole.
    init(stdout: String, stderr: String, ended: Bool = false) {
        streams = [Self.stripEscapes(stdout), Self.stripEscapes(stderr)]
        text = streams.joined(separator: "\n")
        self.ended = ended
    }

    /// The prompt the real CLI prints for the pasted code, without a newline; left out of `tail`.
    private static var codePrompt: Regex<Substring> { #/paste code here[^\n>]*>?/#.ignoresCase() }
    /// What reads as asking for the code (`asksForCode`, `promptCount`).
    private static var asksForCodePattern: Regex<Substring> { #/paste|authorization code|enter the code/#.ignoresCase() }

    /// Removes OSC sequences (an OSC 8 hyperlink's `ESC ] 8 ; ; URI ST` wrapper, ended by `ESC \` or BEL) and then CSI
    /// sequences (colours, cursor moves), leaving the visible text.
    static func stripEscapes(_ text: String) -> String {
        text.replacing(#/\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)/#, with: "")
            .replacing(#/\x1B\[[0-9;?]*[ -\/]*[@-~]/#, with: "")
    }

    /// The first whole http(s) link printed (stdout before stderr). A link is whole once whitespace (its line's newline)
    /// follows it, or the streams ended: a link still arriving (split across writes) is not returned cut short, and
    /// one arriving on stdout keeps a later stderr link from being taken first.
    var url: String? {
        for stream in streams {
            guard let match = stream.firstMatch(of: #/https?://\S+/#) else { continue }
            if match.range.upperBound < stream.endIndex || ended { return String(match.output) }
            return nil
        }
        return nil
    }

    /// Whether the CLI asks for the code from the sign-in page to be pasted. Links are left out first, so a query string
    /// that mentions a code never reads as the prompt.
    var asksForCode: Bool { promptCount > 0 }

    /// How many times the output asks for the code so far: a wrong code makes the CLI ask again.
    var promptCount: Int {
        text.replacing(#/https?://\S+/#, with: "").matches(of: Self.asksForCodePattern).count
    }

    /// The last three non-empty lines that hold no link, without the paste prompt, for error messages; "" when there
    /// are none.
    var tail: String {
        text.replacing(Self.codePrompt, with: "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.firstMatch(of: #/https?://\S+/#) == nil }
            .suffix(3)
            .joined(separator: "\n")
    }
}

/// Signs an account in through the browser (#113): runs `claude auth login --claudeai` under the account's variables
/// (`AccountEnvironment.overlay`) through `ManagedProcess`, in `directory` (the home directory), and hands the sign-in link
/// it prints back to the client. The CLI then waits for the code the browser shows (`submitCode`; it may also finish
/// on its own through a loopback callback, which nothing relies on) and exits.
///
/// At most one login runs per account: a new `start` replaces the running one once its own process has started (a start
/// that can't launch leaves the running login alone), and replaces a start still resolving the account and binary at
/// once. State is in memory only, so no login survives a restart; `ProcessGroupRegistry` (and the ledger) cover a
/// crash. The output is read from the process's stdout and stderr tails every `pollInterval` (the link may be on
/// either, and the paste prompt has no newline); nothing past the link is forwarded: it is only scanned for the paste
/// prompt and quoted in errors.
///
/// Until the link is out, `start` reports through its own result: its own failures throw `launchFailed`, anything else
/// that ends it throws `Interrupted`. Afterwards `onEnd` runs exactly once, however the login ends.
actor AccountLoginService {
    typealias BinaryResolver = @Sendable () async -> URL?

    /// How a login ended.
    enum End: Equatable, Sendable {
        /// The CLI exited 0.
        case succeeded
        /// The CLI exited non-zero or was killed, or `lifetime` ran out; carries the message for the person.
        case failed(String)
        /// `cancel`.
        case cancelled
        /// The connection that owned it ended (`connectionEnded`).
        case connectionLost
        /// A newer `start` for the account took over.
        case replaced
        /// The account was removed.
        case accountRemoved
        /// The daemon is stopping.
        case shutdown
    }

    /// Thrown by `start` when its login was ended, by something other than its own failure, before the link came.
    struct Interrupted: Error, Equatable, Sendable {
        let end: End
    }

    static let arguments = ["auth", "login", "--claudeai"]
    /// `COLUMNS` for the login, so a renderer never wraps the link.
    static let loginColumns = "10000"
    /// How long the CLI may take to print the link.
    static let urlTimeout: Duration = .seconds(20)
    /// How long a login may wait for the browser before it is ended as failed (nobody may ever finish it).
    static let lifetime: Duration = .seconds(15 * 60)
    /// How long a stopped login has between SIGTERM and SIGKILL.
    static let killGrace: Duration = .seconds(2)
    static let pollInterval: Duration = .milliseconds(100)

    private struct Login: Sendable {
        let token: UUID
        let process: ManagedProcess
        /// The connection whose end cancels this login (a new account's); nil when none does.
        let owner: UUID?
        let onNeedsCode: @Sendable () async -> Void
        let onEnd: @Sendable (End) async -> Void
        /// Keeps stdout's line stream drained; the output itself is read from the tails.
        let drain: Task<Void, Never>
        var hasURL = false
        var askedForCode = false
        /// How many prompts the output held when a code was last submitted: one more asks for the code again (the code
        /// was wrong). nil once that re-prompt was reported, or before any submit.
        var promptsAtSubmit: Int?
    }

    private let store: AccountStore
    private let binary: BinaryResolver
    private let environment: @Sendable () async -> [String: String]
    private let directory: URL
    private let registry: ProcessGroupRegistry
    private let urlTimeout: Duration
    private let lifetime: Duration
    private let killGrace: Duration
    private let pollInterval: Duration
    private var logins: [AccountID: Login] = [:]
    /// A `start` still resolving its account, binary and environment (nothing launched yet).
    private struct Pending: Sendable {
        let token: UUID
        let owner: UUID?
    }

    /// The starts that haven't launched yet, so `cancel`, `connectionEnded`, `shutdown` and a newer `start` reach them:
    /// such a start throws `Interrupted` without launching.
    private var pending: [AccountID: Pending] = [:]
    /// Why a login that hadn't handed out its link was ended, for its `start` to throw.
    private var interruptions: [UUID: End] = [:]
    private var shuttingDown = false

    init(
        store: AccountStore, binary: @escaping BinaryResolver, environment: @escaping @Sendable () async -> [String: String],
        directory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), registry: ProcessGroupRegistry = .shared,
        urlTimeout: Duration = AccountLoginService.urlTimeout, lifetime: Duration = AccountLoginService.lifetime,
        killGrace: Duration = AccountLoginService.killGrace, pollInterval: Duration = AccountLoginService.pollInterval
    ) {
        self.store = store
        self.binary = binary
        self.environment = environment
        self.directory = directory
        self.registry = registry
        self.urlTimeout = urlTimeout
        self.lifetime = lifetime
        self.killGrace = killGrace
        self.pollInterval = pollInterval
    }

    /// The login's environment: the shell's without Claude's nesting markers, with the account's variables on top.
    static func environment(base: [String: String], overlay: [String: String]) -> [String: String] {
        let stripped = ClaudeLaunch.strippedVariables
        var environment = base.filter { !stripped.contains($0.key) }
        environment.merge(overlay) { _, new in new }
        // Wide enough that nothing wraps the link across lines.
        environment["COLUMNS"] = loginColumns
        return environment
    }

    func isRunning(_ account: AccountID) -> Bool { logins[account] != nil }

    /// Whether a login for `account` runs or a start for it is still resolving.
    func isActive(_ account: AccountID) -> Bool { logins[account] != nil || pending[account] != nil }

    /// Starts `account`'s sign-in and returns the link the CLI printed. Replaces a login already running for the account.
    /// `invalidRequest` for Default, `accountUnavailable` for an unknown account, `launchFailed` when claude is missing,
    /// can't start, exits before the link or prints none within `urlTimeout` (the message quotes its last lines).
    func start(
        account: AccountID, owner: UUID?,
        onNeedsCode: @escaping @Sendable () async -> Void, onEnd: @escaping @Sendable (End) async -> Void
    ) async throws -> String {
        guard account != Account.defaultID else {
            throw ProtocolError(code: .invalidRequest, message: "Default is your own Claude login; sign it in with claude itself.")
        }
        guard !shuttingDown else { throw Interrupted(end: .shutdown) }
        let token = UUID()
        if let older = pending[account] { interruptions[older.token] = .replaced }
        pending[account] = Pending(token: token, owner: owner)
        defer {
            if pending[account]?.token == token { pending[account] = nil }
            interruptions[token] = nil
        }
        let overlay = try await AccountEnvironment.overlay(for: account, store: store)
        let executable = await binary()
        let base = await environment()
        // Something ended this start while it resolved (a cancel, the account's removal, its connection, a newer start,
        // shutdown): launch nothing.
        guard pending[account]?.token == token else { throw Interrupted(end: interruptions[token] ?? .cancelled) }
        guard !shuttingDown else { throw Interrupted(end: .shutdown) }
        // The request's task was cancelled while it resolved.
        guard !Task.isCancelled else { throw Interrupted(end: .connectionLost) }
        pending[account] = nil
        guard let executable else {
            throw ProtocolError(code: .launchFailed, message: "Can't find claude; set claude.binaryPath in ~/.percolator/config.json")
        }
        let configuration = ProcessConfiguration(
            executable: executable, arguments: Self.arguments,
            environment: Self.environment(base: base, overlay: overlay), currentDirectory: directory
        )
        // Nothing suspends from here until the new login is registered, so concurrent starts for one account replace
        // each other in order and exactly one is left.
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, registry: registry, keepsStdoutTail: true)
        } catch {
            // A start that can't launch replaces nothing: a login already running for the account carries on.
            throw ProtocolError(code: .launchFailed, message: "Couldn't start \(executable.lastPathComponent): \(error)")
        }
        let previous = take(account, because: .replaced)
        logins[account] = Login(
            token: token, process: process, owner: owner, onNeedsCode: onNeedsCode, onEnd: onEnd,
            drain: Task.detached { for await _ in process.output {} }
        )
        if let previous { await finish(previous, .replaced) }
        return try await awaitURL(account: account, token: token)
    }

    /// Writes the pasted code to the CLI. `invalidRequest` when no login is waiting for the browser (none runs, or its
    /// link isn't out yet), the code is empty or spans lines, or the CLI no longer reads its input. If the CLI then asks
    /// again (a wrong code), `onNeedsCode` runs again, once per submit.
    func submitCode(_ account: AccountID, code: String) throws {
        guard let login = logins[account], login.hasURL else {
            throw ProtocolError(code: .invalidRequest, message: "No sign-in is running for this account.")
        }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else {
            throw ProtocolError(code: .invalidRequest, message: "Paste the code the sign-in page shows.")
        }
        let prompts = LoginOutput(stdout: login.process.stdoutText, stderr: login.process.stderrText).promptCount
        do {
            try login.process.write(Data((trimmed + "\n").utf8))
        } catch {
            throw ProtocolError(code: .invalidRequest, message: "The sign-in has already ended.")
        }
        logins[account]?.promptsAtSubmit = prompts
    }

    /// How many paste prompts the running login's pipes have delivered so far (nil when none runs). For tests, which
    /// wait for the readers to drain before submitting a code.
    func promptCount(_ account: AccountID) -> Int? {
        logins[account].map { LoginOutput(stdout: $0.process.stdoutText, stderr: $0.process.stderrText).promptCount }
    }

    /// Kills `account`'s login (SIGTERM, then SIGKILL after `killGrace`). Never runs `claude auth logout`, which would
    /// fall back to the shared login. A start still resolving for the account throws `Interrupted(end)` without launching.
    /// Returns whether a login was running or starting.
    @discardableResult
    func cancel(_ account: AccountID, because end: End = .cancelled) async -> Bool {
        let wasPending = interruptPending(account, end)
        guard let login = take(account, because: end) else { return wasPending }
        await finish(login, end)
        return true
    }

    /// Cancels the logins (running or starting) `connection` owns. Nothing once shutdown has begun: those connections
    /// end because the daemon stops.
    func connectionEnded(_ connection: UUID) async {
        guard !shuttingDown else { return }
        for (account, waiting) in pending where waiting.owner == connection { _ = interruptPending(account, .connectionLost) }
        let owned = logins.filter { $0.value.owner == connection }.keys.compactMap { take($0, because: .connectionLost) }
        await withTaskGroup(of: Void.self) { group in
            for login in owned { group.addTask { await self.finish(login, .connectionLost) } }
        }
    }

    /// From now on `start` refuses and `connectionEnded` does nothing. `Daemon.stop` calls this before the server drains.
    func beginShutdown() {
        shuttingDown = true
    }

    /// Kills every login; starts still resolving throw `Interrupted(.shutdown)` without launching.
    func shutdown() async {
        shuttingDown = true
        for account in Array(pending.keys) { _ = interruptPending(account, .shutdown) }
        let all = Array(logins.keys).compactMap { take($0, because: .shutdown) }
        await withTaskGroup(of: Void.self) { group in
            for login in all { group.addTask { await self.finish(login, .shutdown) } }
        }
    }

    // MARK: Private

    /// Polls the output until the link, an exit, `urlTimeout` or cancellation of the calling task. A cancelled request
    /// was abandoned by its connection, so it ends as `.connectionLost` (`.shutdown` once shutdown has begun).
    private func awaitURL(account: AccountID, token: UUID) async throws -> String {
        let deadline = ContinuousClock.now + urlTimeout
        while true {
            guard let login = logins[account], login.token == token else {
                throw Interrupted(end: interruptions.removeValue(forKey: token) ?? .cancelled)
            }
            let exited = login.process.termination != nil
            // Once it has exited, let its output drain so the link or the error is complete.
            if exited { _ = await login.process.waitForExit() }
            guard logins[account]?.token == token else { continue }
            let output = LoginOutput(stdout: login.process.stdoutText, stderr: login.process.stderrText, ended: exited)
            if let url = output.url {
                logins[account]?.hasURL = true
                Task { await self.watch(account: account, token: token) }
                return url
            }
            if exited {
                logins[account] = nil
                // The leader is gone; anything it left in its group goes too.
                await stop(login)
                let message = output.tail.isEmpty ? "claude exited before it printed a sign-in link." : output.tail
                throw ProtocolError(code: .launchFailed, message: message)
            }
            if Task.isCancelled {
                logins[account] = nil
                await stop(login)
                throw Interrupted(end: shuttingDown ? .shutdown : .connectionLost)
            }
            if ContinuousClock.now >= deadline {
                logins[account] = nil
                await stop(login)
                let detail = output.tail.isEmpty ? "" : "\n" + output.tail
                throw ProtocolError(code: .launchFailed, message: "claude didn't print a sign-in link in time." + detail)
            }
            try? await Task.sleep(for: pollInterval)
        }
    }

    /// After the link: reports the paste prompt once (and again when it comes back after a submitted code), then how
    /// the login ends (the CLI exits, or `lifetime` runs out).
    private func watch(account: AccountID, token: UUID) async {
        let deadline = ContinuousClock.now + lifetime
        while let login = logins[account], login.token == token {
            if let termination = login.process.termination {
                _ = await login.process.waitForExit()
                guard let current = logins[account], current.token == token else { return }
                logins[account] = nil
                // The leader is gone; anything it left in its group goes too, before the end is reported.
                await stop(current)
                let tail = LoginOutput(stdout: current.process.stdoutText, stderr: current.process.stderrText).tail
                await current.onEnd(Self.end(of: termination, tail: tail))
                return
            }
            let output = LoginOutput(stdout: login.process.stdoutText, stderr: login.process.stderrText)
            if !login.askedForCode, output.asksForCode {
                logins[account]?.askedForCode = true
                await login.onNeedsCode()
                continue
            }
            if let prompts = login.promptsAtSubmit, output.promptCount > prompts {
                logins[account]?.promptsAtSubmit = nil
                await login.onNeedsCode()
                continue
            }
            if ContinuousClock.now >= deadline {
                logins[account] = nil
                await finish(login, .failed("The sign-in wasn't finished in time; try again."))
                return
            }
            try? await Task.sleep(for: pollInterval)
        }
    }

    static func end(of termination: Termination, tail: String) -> End {
        switch termination {
        case .exited(0): .succeeded
        case let .exited(status): .failed(tail.isEmpty ? "Login failed (exit status \(status))." : tail)
        case let .signaled(signal): .failed(tail.isEmpty ? "Login failed (signal \(signal))." : tail)
        }
    }

    /// Takes `account`'s login out of `logins` and, if its `start` is still waiting for the link, records `end` for it to
    /// throw, in one step: a `start` that wakes before `finish` runs must find why its login went.
    private func take(_ account: AccountID, because end: End) -> Login? {
        guard let login = logins.removeValue(forKey: account) else { return nil }
        if !login.hasURL { interruptions[login.token] = end }
        return login
    }

    /// Ends a login already taken out of `logins` (`take`, which recorded the interruption for a `start` still waiting
    /// for the link); `onEnd(end)` runs once the process is gone if the link was out.
    private func finish(_ login: Login, _ end: End) async {
        await stop(login)
        if login.hasURL { await login.onEnd(end) }
    }

    /// Takes `account`'s pending start out, recording `end` for it to throw. Returns whether one was pending.
    private func interruptPending(_ account: AccountID, _ end: End) -> Bool {
        guard let waiting = pending.removeValue(forKey: account) else { return false }
        interruptions[waiting.token] = end
        return true
    }

    /// Every stop goes through here. It runs in a task of its own, outside the caller's: a cancelled caller (an abandoned
    /// request) would otherwise cut `terminate`'s grace short and leave the group registered.
    private func stop(_ login: Login) async {
        let grace = killGrace
        await Task { await Self.stop(login, grace: grace) }.value
    }

    private static func stop(_ login: Login, grace: Duration) async {
        login.drain.cancel()
        await login.process.terminate(grace: grace)
    }
}

extension AccountLoginService.End {
    /// Whether a login ending this way takes a new account with it: the person never finished signing it in.
    var removesNewAccount: Bool {
        switch self {
        case .failed, .cancelled, .connectionLost: true
        case .succeeded, .replaced, .accountRemoved, .shutdown: false
        }
    }

    /// What `account.login` answers when its login ended this way before handing out the link.
    var interruption: ProtocolError {
        switch self {
        case .accountRemoved: ProtocolError(code: .accountUnavailable, message: "The account was removed.")
        case .replaced: ProtocolError(code: .launchFailed, message: "Another sign-in for this account started.")
        case .shutdown: ProtocolError(code: .launchFailed, message: "Percolator is shutting down.")
        case .cancelled, .connectionLost: ProtocolError(code: .launchFailed, message: "The sign-in was cancelled.")
        case let .failed(message): ProtocolError(code: .launchFailed, message: message)
        case .succeeded: ProtocolError(code: .internalError, message: "The sign-in ended before it handed out a link.")
        }
    }
}
