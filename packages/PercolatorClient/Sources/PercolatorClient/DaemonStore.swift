import Foundation
import Observation
import PercolatorProtocol

/// The app's mirror of one daemon's state: the Welcome snapshot plus events, kept current across reconnects.
/// State changes only from a Welcome or an event; an intent's own answer is inserted only if its event hasn't arrived.
/// Conversation and terminal streams are not here: views subscribe to them through `client`.
@MainActor @Observable
public final class DaemonStore {
    public enum Connection: Equatable, Sendable {
        case connecting
        case connected(daemonVersion: String)
        /// Lost the daemon; `attempt` counts failures since the last good connection. The last state stays visible.
        case reconnecting(attempt: Int)
        /// The daemon speaks another protocol version; `onVersionMismatch` was asked to replace it (once per streak).
        case versionMismatch
        /// A failure the person must resolve first (`PermanentConnectError`, e.g. a changed host key): the store stopped
        /// trying; `start()` or `restart()` tries again. `reason` describes `blockingError`.
        case blocked(reason: String)
    }

    public private(set) var connection: Connection = .connecting
    public private(set) var hostID: HostID?
    public private(set) var projects: [Project] = []
    public private(set) var accounts: [Account] = []
    /// Browser sign-ins by account, from `startAccountLogin`'s answer and the `account.loginNeedsCode`/`account.loginResult`
    /// events. Cleared on every (re)connect: a sign-in doesn't survive the daemon, and its events may have been missed.
    public private(set) var accountLogins: [AccountID: AccountLoginState] = [:]
    public private(set) var sessionsByID: [SessionID: Session] = [:]
    /// Seq of the last event applied (or the Welcome's).
    public private(set) var lastSeq: UInt64 = 0
    /// The daemon run `lastSeq` belongs to (`Welcome.epoch`); a different epoch after a reconnect means the daemon
    /// restarted and any remembered seq is meaningless. `nil` before the first Welcome or from a daemon without one.
    public private(set) var epoch: String?
    public private(set) var link: (any DaemonLink)?
    /// The replace hook already ran for this mismatch streak and the daemon still speaks another version, so it is
    /// not retried on its own: another copy of the app probably owns the daemon. Cleared on the next connection.
    public private(set) var mismatchPersists = false
    /// What the daemon said about the mismatch, while `connection == .versionMismatch`.
    public private(set) var mismatchDetail: String?
    /// Why the store stopped trying, while `connection` is `.blocked`.
    public private(set) var blockingError: (any PermanentConnectError)?

    /// Sessions whose topic callers follow, with how many; re-sent on every connect.
    @ObservationIgnored private var followedSessions: [SessionID: Int] = [:]
    @ObservationIgnored private let connector: any DaemonConnecting
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let onVersionMismatch: (@Sendable () async -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The run loop returned on its own (blocked): `start()` may run a new one.
    @ObservationIgnored private var runEnded = false
    /// Bumped by every `start()` and `stop()`: a stop whose wait saw a newer one leaves the state to it.
    @ObservationIgnored private var lifecycle = 0
    /// The loop whose link `link` is: only that loop clears it (an older loop winding down never touches a newer link).
    @ObservationIgnored private var linkOwner: Int?
    /// Loops started so far (each `run` is numbered by it).
    @ObservationIgnored private(set) var loopsStarted = 0
    @ObservationIgnored private var mismatchHookRan = false

    public init(
        connector: any DaemonConnecting,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onVersionMismatch: (@Sendable () async -> Void)? = nil
    ) {
        self.connector = connector
        self.backoff = backoff
        self.sleep = sleep
        self.onVersionMismatch = onVersionMismatch
    }

    /// Sessions by creation time (the daemon's order).
    public var sessions: [Session] { sessionsByID.values.sorted {
            $0.createdAt == $1.createdAt ? $0.id.description < $1.id.description : $0.createdAt < $1.createdAt
        } }

    public func session(_ id: SessionID) -> Session? { sessionsByID[id] }

    /// The live `DaemonClient`, for views that subscribe to terminal or agent streams.
    public var client: DaemonClient? { (link as? DaemonClientLink)?.client }

    // MARK: Connection

    /// Starts the connect loop; a no-op while it runs. After a `.blocked` stop it starts a new loop.
    /// A `start()` while a `stop()` is still winding the old loop down is honoured: the new loop runs and the stop
    /// leaves its state alone.
    public func start() {
        guard task == nil || runEnded else { return }
        runEnded = false
        blockingError = nil
        lifecycle += 1
        loopsStarted += 1
        let loop = loopsStarted
        task = Task { await run(loop: loop) }
    }

    /// A connect loop is running (started, not stopped, not blocked).
    public var isRunning: Bool { task != nil && !runEnded }

    public func stop() async {
        let old = task
        task = nil
        runEnded = false
        lifecycle += 1
        let mine = lifecycle
        old?.cancel()
        await old?.value
        // A start() came in while the old loop wound down: the state is the new loop's now.
        guard lifecycle == mine else { return }
        connection = .connecting
        mismatchPersists = false
        mismatchDetail = nil
        mismatchHookRan = false
        blockingError = nil
        let current = link
        link = nil
        linkOwner = nil
        await current?.close()
    }

    /// Drops any connection and connects again from the first attempt (after the person fixed what blocked it).
    public func restart() async {
        await stop()
        start()
    }

    /// `attempt` resets only once a link delivered at least one event, so a daemon that accepts connections and then
    /// drops them keeps backing off instead of retrying at the initial delay forever.
    /// State writes after an await check `Task.isCancelled`: a stopped loop may still be winding down beside a new one.
    private func run(loop: Int) async {
        var attempt = 0
        while !Task.isCancelled {
            if connection != .versionMismatch { connection = attempt == 0 ? .connecting : .reconnecting(attempt: attempt) }
            do {
                let link = try await connector.connect()
                guard !Task.isCancelled else {
                    await link.close()
                    return
                }
                // Topics go out before the link is exposed: a stream resubscribing off `client` finds its topic already held.
                do {
                    try await resendTopics(on: link)
                } catch {
                    await link.close()
                    throw error
                }
                guard !Task.isCancelled else {
                    await link.close()
                    return
                }
                adopt(link)
                linkOwner = loop
                var sawEvent = false
                for await sequenced in link.events {
                    sawEvent = true
                    apply(sequenced)
                }
                if linkOwner == loop {
                    self.link = nil
                    linkOwner = nil
                }
                await link.close()
                guard !Task.isCancelled else { return }
                attempt = sawEvent ? 1 : attempt + 1
                connection = .reconnecting(attempt: attempt)
            } catch let error as ProtocolError where error.code == .versionMismatch {
                guard !Task.isCancelled else { return }
                attempt += 1
                connection = .versionMismatch
                mismatchDetail = error.message
                // Replacing the daemon kills its terminals and agents: once per streak, never on a loop.
                if mismatchHookRan {
                    mismatchPersists = true
                } else {
                    mismatchHookRan = true
                    await onVersionMismatch?()
                }
            } catch let error as any PermanentConnectError {
                guard !Task.isCancelled else { return }
                // Retrying can't fix it: stop here until the person acts (`start()`/`restart()`).
                block(error)
                return
            } catch {
                guard !Task.isCancelled else { return }
                attempt += 1
                connection = .reconnecting(attempt: attempt)
            }
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    /// Synchronous on purpose: `runEnded` turns true only as the loop returns, so a `start()` can't run a second loop
    /// beside this one. No link is open here: the loop closed its own before reconnecting.
    private func block(_ error: any PermanentConnectError) {
        blockingError = error
        connection = .blocked(reason: String(describing: error))
        runEnded = true
    }

    // MARK: Topics

    /// Follows `session`'s topic (`sub session:<id>`): a remote daemon delivers a session's agent, terminal and diff
    /// streams only to connections that did. Reference-counted per session: the first follow sends `sub`, the last
    /// `unfollowSession` sends `unsub`. Held across reconnects (re-sent before the new link is exposed); a send that
    /// fails or has no connection is not an error, the next connect sends it.
    public func followSession(_ session: SessionID) async {
        followedSessions[session, default: 0] += 1
        guard followedSessions[session] == 1, let link else { return }
        _ = try? await link.request(.sub(.session(session)))
    }

    public func unfollowSession(_ session: SessionID) async {
        guard let count = followedSessions[session] else { return }
        guard count == 1 else {
            followedSessions[session] = count - 1
            return
        }
        followedSessions[session] = nil
        guard let link else { return }
        _ = try? await link.request(.unsub(.session(session)))
    }

    /// Brings the daemon's topics for `link` in line with `followedSessions`. The sends suspend, and a follow or unfollow
    /// arriving meanwhile finds no link to send on, so it repeats until nothing changed during a pass.
    private func resendTopics(on link: any DaemonLink) async throws {
        var sent: Set<SessionID> = []
        while true {
            let wanted = Set(followedSessions.keys)
            let toSend = wanted.subtracting(sent)
            let toDrop = sent.subtracting(wanted)
            if toSend.isEmpty, toDrop.isEmpty { return }
            for session in toSend {
                sent.insert(session)
                if case .failure(let error) = try await link.request(.sub(.session(session))) { throw error }
            }
            for session in toDrop {
                sent.remove(session)
                _ = try? await link.request(.unsub(.session(session)))
            }
        }
    }

    private func adopt(_ link: any DaemonLink) {
        let welcome = link.welcome
        self.link = link
        hostID = welcome.hostID
        projects = welcome.snapshot.projects
        accounts = welcome.snapshot.accounts
        accountLogins = [:]
        sessionsByID = Dictionary(welcome.snapshot.sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
        lastSeq = welcome.seq
        epoch = welcome.epoch
        connection = .connected(daemonVersion: welcome.daemonVersion)
        mismatchHookRan = false
        mismatchPersists = false
        mismatchDetail = nil
    }

    private func apply(_ sequenced: SequencedEvent) {
        guard sequenced.seq > lastSeq else { return }
        lastSeq = sequenced.seq
        switch sequenced.event {
        case .projectUpserted(let project): upsert(project)
        case .sessionUpserted(let session): sessionsByID[session.id] = session
        case .accountsUpdated(let accounts):
            self.accounts = accounts
            // A finished sign-in of an account the daemon removed (a new account whose sign-in failed) has nothing to show.
            let known = Set(accounts.map(\.id))
            accountLogins = accountLogins.filter { id, state in
                if case .finished = state { known.contains(id) } else { true }
            }
        case .accountLoginNeedsCode(let target):
            // Asked again after a submitted code: that code didn't work.
            let asked = accountLogins[target.accountID]
            accountLogins[target.accountID] = asked == .checkingCode || asked == .codeRejected ? .codeRejected : .needsCode
        case .accountLoginResult(let result):
            accountLogins[result.accountID] = .finished(error: result.ok ? nil : result.error ?? String(localized: "The sign-in failed."))
        case .pairingRequested, .pairingResult, .devicesUpdated:
            break // Remote pairing is surfaced by #157 (per-host stores).
        }
    }

    private static func projectOrder(_ a: Project, _ b: Project) -> Bool {
        switch a.name.localizedStandardCompare(b.name) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: a.id.description < b.id.description
        }
    }

    private func upsert(_ project: Project) {
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            projects.append(project)
            projects.sort(by: Self.projectOrder)
        }
    }

    // MARK: Intents

    private func send(_ request: Request) async throws -> Response {
        guard let link else { throw ClientError.connectionClosed }
        let response = try await link.request(request)
        if case .failure(let error) = response { throw error }
        return response
    }

    @discardableResult
    public func addProject(path: String) async throws -> Project {
        guard case .project(let project) = try await send(.projectAdd(ProjectAddParams(path: path))) else { throw ClientError.unexpectedResponse }
        if !projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    @discardableResult
    public func createSession(projectID: ProjectID, name: String, workspace: WorkspaceRequest?, accountID: AccountID? = nil) async throws -> Session {
        let params = SessionCreateParams(projectID: projectID, name: name, workspace: workspace, accountID: accountID)
        guard case .session(let session) = try await send(.sessionCreate(params)) else { throw ClientError.unexpectedResponse }
        if sessionsByID[session.id] == nil { sessionsByID[session.id] = session }
        return session
    }

    @discardableResult
    public func archiveSession(_ id: SessionID, removeWorktree: Bool, force: Bool) async throws -> Session {
        let params = SessionArchiveParams(sessionID: id, removeWorktree: removeWorktree, force: force)
        guard case .session(let session) = try await send(.sessionArchive(params)) else { throw ClientError.unexpectedResponse }
        return session
    }

    /// Tells the daemon a client is showing the session, which clears its unread flag. The change arrives as an event.
    @discardableResult
    public func markSeen(_ id: SessionID) async throws -> Session {
        guard case .session(let session) = try await send(.sessionMarkSeen(SessionTarget(sessionID: id))) else { throw ClientError.unexpectedResponse }
        return session
    }

    @discardableResult
    public func applyLayout(_ op: LayoutOp, to session: SessionID) async throws -> Session {
        guard case .session(let updated) = try await send(.layoutApply(LayoutApplyParams(sessionID: session, op: op))) else { throw ClientError.unexpectedResponse }
        return updated
    }

    @discardableResult
    public func openAgentInTerminal(_ agent: AgentID, interrupt: Bool, cols: UInt16 = 80, rows: UInt16 = 24) async throws -> TerminalInfo {
        let params = OpenInTerminalParams(agentID: agent, interrupt: interrupt, cols: cols, rows: rows)
        guard case .terminal(let info) = try await send(.agentOpenInTerminal(params)) else { throw ClientError.unexpectedResponse }
        return info
    }

    @discardableResult
    public func returnAgentToRendered(_ agent: AgentID) async throws -> Session {
        guard case .session(let session) = try await send(.agentReturnToRendered(AgentTarget(agentID: agent))) else { throw ClientError.unexpectedResponse }
        return session
    }

    @discardableResult
    public func openTerminal(session: SessionID, preset: String? = nil, cols: UInt16 = 80, rows: UInt16 = 24) async throws -> TerminalInfo {
        let params = TerminalOpenParams(sessionID: session, preset: preset, cols: cols, rows: rows)
        guard case .terminal(let info) = try await send(.terminalOpen(params)) else { throw ClientError.unexpectedResponse }
        return info
    }

    @discardableResult
    public func restartTerminal(_ id: TerminalID, cols: UInt16 = 80, rows: UInt16 = 24) async throws -> TerminalInfo {
        guard case .terminal(let info) = try await send(.terminalRestart(TerminalRestartParams(terminalID: id, cols: cols, rows: rows))) else { throw ClientError.unexpectedResponse }
        return info
    }

    public func closeTerminal(_ id: TerminalID) async throws {
        guard case .accepted = try await send(.terminalClose(TerminalTarget(terminalID: id))) else { throw ClientError.unexpectedResponse }
    }

    public func projectTrust(_ id: ProjectID) async throws -> ProjectTrustStatus {
        guard case .projectTrust(let status) = try await send(.projectTrust(ProjectTarget(projectID: id))) else { throw ClientError.unexpectedResponse }
        return status
    }

    @discardableResult
    public func setProjectTrust(_ id: ProjectID, hash: String?) async throws -> Project {
        guard case .project(let project) = try await send(.projectSetTrust(SetTrustParams(projectID: id, hash: hash))) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    /// Sets the project's own tint (`#RRGGBB`), or nil to go back to the default.
    @discardableResult
    public func setProjectTint(_ id: ProjectID, tint: String?) async throws -> Project {
        guard case .project(let project) = try await send(.projectSetTint(SetTintParams(projectID: id, tint: tint))) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }

    // MARK: Accounts (the list itself changes only through the `accounts` event)

    @discardableResult
    public func createAccount(label: String) async throws -> Account {
        guard case .account(let account) = try await send(.accountCreate(AccountCreateParams(label: label))) else { throw ClientError.unexpectedResponse }
        return account
    }

    public func renameAccount(_ id: AccountID, label: String) async throws {
        guard case .account = try await send(.accountRename(AccountRenameParams(accountID: id, label: label))) else { throw ClientError.unexpectedResponse }
    }

    public func removeAccount(_ id: AccountID, force: Bool) async throws {
        guard case .accepted = try await send(.accountRemove(AccountRemoveParams(accountID: id, force: force))) else { throw ClientError.unexpectedResponse }
    }

    public func refreshAccount(_ id: AccountID) async throws {
        guard case .account = try await send(.accountRefresh(AccountTarget(accountID: id))) else { throw ClientError.unexpectedResponse }
    }

    /// Starts `id`'s browser sign-in and returns the link to open (http or https only; anything else is refused and that
    /// sign-in cancelled). `isNew`: the account was created for this sign-in, so the daemon removes it if the sign-in
    /// fails, is cancelled or this app's connection ends first. Its events may overtake this answer, so the answer only
    /// sets `.waiting` when no event has set the state yet.
    public func startAccountLogin(_ id: AccountID, isNew: Bool) async throws -> URL {
        accountLogins[id] = nil
        guard case .accountLoginURL(let link) = try await send(.accountLogin(AccountLoginParams(accountID: id, isNewAccount: isNew))) else {
            throw ClientError.unexpectedResponse
        }
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else {
            _ = try? await send(.accountLoginCancel(AccountTarget(accountID: id)))
            accountLogins[id] = nil
            throw ClientError.unexpectedResponse
        }
        if accountLogins[id] == nil { accountLogins[id] = .waiting }
        return url
    }

    /// The code the sign-in page showed, for a sign-in that takes one (`.needsCode`, `.codeRejected`): the state is
    /// `.checkingCode` until the result, or `.codeRejected` when the CLI asks again. Set before the request goes out, so
    /// an `account.loginNeedsCode` overtaking the answer still reads as a rejection; a refused submit restores it.
    public func submitAccountLoginCode(_ id: AccountID, code: String) async throws {
        let before = accountLogins[id]
        if before?.takesCode == true { accountLogins[id] = .checkingCode }
        do {
            guard case .accepted = try await send(.accountLoginSubmitCode(AccountLoginCodeParams(accountID: id, code: code))) else {
                throw ClientError.unexpectedResponse
            }
        } catch {
            if accountLogins[id] == .checkingCode { accountLogins[id] = before }
            throw error
        }
    }

    /// Stops `id`'s sign-in (no result follows) and forgets its state.
    public func cancelAccountLogin(_ id: AccountID) async throws {
        guard case .accepted = try await send(.accountLoginCancel(AccountTarget(accountID: id))) else { throw ClientError.unexpectedResponse }
        accountLogins[id] = nil
    }

    /// Pins the session to an account (nil: back to the default). Refused with `accountLocked` once Claude has a conversation.
    public func setSessionAccount(_ sessionID: SessionID, accountID: AccountID?) async throws {
        guard case .session(let session) = try await send(.sessionSetAccount(SetAccountParams(sessionID: sessionID, accountID: accountID))) else { throw ClientError.unexpectedResponse }
        if sessionsByID[session.id] != nil { sessionsByID[session.id] = session }
    }

    public func setProjectDefaultAccount(_ projectID: ProjectID, accountID: AccountID?) async throws {
        guard case .project(let project) = try await send(.projectSetDefaultAccount(SetProjectAccountParams(projectID: projectID, accountID: accountID))) else { throw ClientError.unexpectedResponse }
        if projects.contains(where: { $0.id == project.id }) { upsert(project) }
    }
}
