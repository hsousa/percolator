import Foundation
import PercolatorProtocol

/// Who a site gate is for: the session's agent (its tools, #321), or an unverified local client acting as one (ADR 0007,
/// #520) on its socket connection.
enum BrowserCaller: Hashable, Sendable {
    case agent
    case unverified(UUID)

    var connection: UUID? {
        if case .unverified(let id) = self { return id }
        return nil
    }
}

/// Per-site approval for an agent's browser tools (#321): decides whether `(session, url)` may be acted on from the
/// project's grants (a public site with no decision passes while `browser.publicSites` is `allow`, #962), and otherwise asks the person (one prompt per (session, site, caller), shared by concurrent callers).
/// An unverified caller (#547) is named in its prompt (`asker`), never shares the agent's, and its answers are its
/// connection's alone: kept until the connection ends, never stored as grants; only a project deny binds it.
/// Every state change happens before the `await` that announces it; between a lookup and the waiter's registration
/// there is no suspension point that could let an `answer` slip past unnoticed.
actor BrowserApprovals {
    static let defaultTimeout: Duration = .seconds(30)
    /// Open prompts per session; one more distinct site fails at once instead of piling up.
    static let maxPendingPerSession = 4
    /// The discovered-loopback result is reused this long per session (one `lsof` scan per op otherwise).
    static let loopbackCacheTTL: Duration = .seconds(2)
    /// `BrowserApprovalRequest.url` cap (scheme, host, port, path only).
    static let maxDisplayURLBytes = 512
    typealias Publish = @Sendable (Event) async -> Void
    typealias Notify = @Sendable (BrowserApprovalRequest) async -> Void

    private struct Key: Hashable {
        var session: SessionID
        var site: String
        /// The unverified caller's connection; nil = the agent.
        var connection: UUID?
    }

    /// What one unverified connection was answered, per session and site.
    private struct CallerSite: Hashable {
        var session: SessionID
        var project: String
        var site: String
    }

    private struct Pending {
        var request: BrowserApprovalRequest
        var key: Key
        var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
        var timeoutTask: Task<Void, Never>?
        /// `browserApprovalRequested` has been published (so a resolved must follow).
        var announced = false
        /// The creating caller hasn't registered its waiter yet: a removal meanwhile is handed to it in `orphaned`.
        var creatorPending = true
    }

    private let store: BrowserGrantStore
    private let publish: Publish
    private let notify: Notify
    private let discoveredLoopback: @Sendable (SessionID) async -> Set<Int>
    private let publicSites: @Sendable () async -> BrowserPublicSites
    private let clock: any Clock<Duration>
    private let timeout: Duration
    /// Test seam: awaited by `answer` right before an allow/deny is persisted.
    private let beforePersist: (@Sendable () async -> Void)?

    private var pending: [String: Pending] = [:]
    private var pendingKeys: [Key: String] = [:]
    private var order: [String] = []
    /// session -> project -> sites (the project lets `dropProject` forget them).
    private var allowOnce: [SessionID: [String: Set<String>]] = [:]
    /// Unverified connections' answers (#547): true = allowed, false = denied.
    private var callerAnswers: [UUID: [CallerSite: Bool]] = [:]
    /// Connections closing (`dropCaller`) until `forgetCaller`: their in-flight requests open no prompt.
    private var closingCallers: Set<UUID> = []
    /// Words where an unverified connection's process runs (the person gate's, #500); unset: `PersonOrigin.unknownLocal`.
    private var askerOrigin: (@Sendable (UUID) async -> String)?
    private var orphaned: [String: Result<Void, any Error>] = [:]
    /// Answered prompts whose allow/deny is being persisted: out of `pending`, not finished yet. A creator that registers
    /// meanwhile joins here (#413) and resumes with the answer once the write completed.
    private var settling: [String: Pending] = [:]
    private var nextWaiter = 0
    private var loopbackCache: [SessionID: (token: Int, ports: Set<Int>)] = [:]
    private var nextLoopbackToken = 0
    /// Bumped right before a decision is persisted and again once the write completed: a lookup that overlapped either is repeated.
    private var answerEpoch = 0

    init(store: BrowserGrantStore, publish: @escaping Publish, notify: @escaping Notify,
         discoveredLoopback: @escaping @Sendable (SessionID) async -> Set<Int>,
         publicSites: @escaping @Sendable () async -> BrowserPublicSites = { .ask },
         clock: any Clock<Duration> = ContinuousClock(), timeout: Duration = BrowserApprovals.defaultTimeout,
         beforePersist: (@Sendable () async -> Void)? = nil) {
        self.store = store
        self.publish = publish
        self.notify = notify
        self.discoveredLoopback = discoveredLoopback
        self.publicSites = publicSites
        self.clock = clock
        self.timeout = timeout
        self.beforePersist = beforePersist
    }

    var pendingCount: Int { pending.count }

    /// Names unverified callers in their prompts (set with the person gate, `Daemon.enforcePersonGate`).
    func setAskerOrigin(_ origin: @escaping @Sendable (UUID) async -> String) {
        askerOrigin = origin
    }
    /// Test seam: callers suspended on a prompt.
    var waiterCount: Int { [pending, settling].reduce(0) { $1.values.reduce($0) { $0 + $1.waiters.count } } }

    /// Every still-pending prompt in arrival order, announced or not (replayed to a connection that joins late). One whose
    /// `requested` is still being published may be in neither the welcome snapshot nor the live stream for that
    /// connection, so it is included; the client dedupes by id.
    func pendingRequests() -> [BrowserApprovalRequest] {
        order.compactMap { pending[$0]?.request }
    }

    /// Returns when `url`'s site may be acted on, or throws `siteDenied` / `approvalRequired` / `CancellationError`.
    func authorize(session: SessionID, tab: BrowserTabID?, project: String, url: String, caller: BrowserCaller = .agent) async throws {
        try Task.checkCancellation()
        guard let site = PublicSuffix.approvalSite(forURL: url) else {
            throw ProtocolError(code: .invalidRequest, message: "Not a browsable URL")
        }
        let broader = Self.denyingSites(url, site: site)
        if let port = Self.loopbackPort(url), await loopbackPorts(session).contains(port) {
            // No approval needed, but a saved Deny still binds: the loop below refuses it.
            var denied = false
            for saved in [site] + broader where !denied { denied = await store.decision(project: project, site: saved) == .deny }
            if !denied { return }
        }
        let key = Key(session: session, site: site, connection: caller.connection)
        var asker: String?
        var decision: BrowserSiteDecision?
        var firstGrant = false
        var allowedAsPublic = false
        while true {
            let epoch = answerEpoch
            let saved = await store.lookup(project: project, site: site, broader: broader)
            decision = saved.decision
            // #962: read before the epoch check, so a Deny saved meanwhile repeats the lookups. An unreadable grant may
            // be a Deny: ask.
            allowedAsPublic = false
            if decision == nil, saved.complete, caller == .agent, Self.isPublic(url) {
                allowedAsPublic = await publicSites() == .allow
            }
            // The note is about the project's grants, which an unverified caller's answer never writes (#547).
            firstGrant = decision == nil && caller == .agent ? !(await store.hasGrants(project: project)) : false
            // Where an unverified caller runs (a process-tree walk), read only when it may have to ask; then the lookups
            // run again, so nothing suspends between them and the waiter's registration.
            if asker == nil, decision != .deny, let connection = caller.connection, !closingCallers.contains(connection),
               callerAnswer(connection, session: session, project: project, site: site) == nil, pendingKeys[key] == nil {
                asker = await askerOrigin?(connection) ?? PersonOrigin.unknownLocal
                continue
            }
            if epoch == answerEpoch { break }
        }
        try Task.checkCancellation()
        // No suspension from here to the waiter's registration.
        if decision == .deny { throw Self.denied(site) }
        if let connection = caller.connection {
            // #547: the agent's grants and allow-once never cover an unverified caller; its own answers do.
            switch callerAnswer(connection, session: session, project: project, site: site) {
            case true?: return
            case false?: throw Self.denied(site)
            case nil: break
            }
        } else {
            if decision == .allow || allowedAsPublic { return }
            if allowOnce[session]?[project]?.contains(site) == true { return }
        }
        if let connection = caller.connection, closingCallers.contains(connection) { throw Self.cancelled(site) }
        if let id = pendingKeys[key] {
            try await wait(on: id, creator: false)
            return
        }
        // Agent and unverified callers count apart: an impostor can't fill the agent's slots.
        let isAgent = key.connection == nil
        guard pending.values.filter({ $0.key.session == session && ($0.key.connection == nil) == isAgent }).count
                < Self.maxPendingPerSession else {
            throw ProtocolError(code: .approvalRequired,
                                message: "Too many pending approvals; answer or dismiss the open ones in Percolator")
        }
        // Its prompt (or answer) went while the lookups ran: named the fallback way rather than suspend again.
        if !isAgent, asker == nil { asker = PersonOrigin.unknownLocal }
        let request = BrowserApprovalRequest(id: UUID().uuidString, sessionID: session, tabID: tab, project: project,
                                             site: site, url: Self.displayURL(url), firstGrant: firstGrant, asker: asker)
        pending[request.id] = Pending(request: request, key: key, timeoutTask: startTimeout(request.id))
        pendingKeys[key] = request.id
        order.append(request.id)
        await publish(.browserApprovalRequested(request))
        if pending[request.id] != nil {
            pending[request.id]?.announced = true
            await notify(request)
        } else if settling[request.id] != nil {
            // Answered while the request was being published, still persisting: `finish` announces the end.
            settling[request.id]?.announced = true
        } else if let outcome = orphaned.removeValue(forKey: request.id) {
            // Removed while the request was being published: nobody has announced the end yet.
            await publish(.browserApprovalResolved(request.id))
            try outcome.get()
            return
        }
        try await wait(on: request.id, creator: true)
    }

    /// The person's answer. The entry leaves the table first, so a racing answer or timeout finds nothing; it waits in
    /// `settling` while the decision is persisted, so a creator registering meanwhile still gets the outcome.
    func answer(requestID: String, _ answer: BrowserApprovalAnswer) async throws {
        guard let taken = take(requestID) else { throw Self.noSuchApproval }
        let request = taken.request
        if let connection = taken.key.connection {
            // #547: that connection's alone, never a grant (nothing to persist, so no `settling`).
            let allowed = answer != .deny
            callerAnswers[connection, default: [:]][CallerSite(session: request.sessionID, project: request.project, site: request.site)] = allowed
            await finish(taken, allowed ? .success(()) : .failure(Self.denied(request.site)))
            return
        }
        settling[requestID] = taken
        let result: Result<Void, any Error>
        switch answer {
        case .allow:
            await beforePersist?()
            answerEpoch += 1
            await store.set(project: request.project, site: request.site, .allow)
            answerEpoch += 1
            result = .success(())
        case .allowOnce:
            allowOnce[request.sessionID, default: [:]][request.project, default: []].insert(request.site)
            result = .success(())
        case .deny:
            await beforePersist?()
            answerEpoch += 1
            await store.set(project: request.project, site: request.site, .deny)
            answerEpoch += 1
            result = .failure(Self.denied(request.site))
        }
        guard let entry = settling.removeValue(forKey: requestID) else { return }
        await finish(entry, result)
    }

    /// Forgets every session's allow-once entry for `site` in `project`, and unverified callers' answers for it (the
    /// person revoked it).
    func dropAllowOnce(project: String, site: String) {
        for session in Array(allowOnce.keys) {
            allowOnce[session]?[project]?.remove(site)
            if allowOnce[session]?[project]?.isEmpty == true { allowOnce[session]?[project] = nil }
            if allowOnce[session]?.isEmpty == true { allowOnce[session] = nil }
        }
        // Its Allows only: a program the person denied doesn't get to ask again.
        dropCallerAnswers { $0.key.project == project && $0.key.site == site && $0.value }
    }

    /// An unverified caller's connection is closing (#547), before the server waits for its in-flight requests: its
    /// prompts resolve (`approvalRequired`, cancelled), its answers go, and it opens no prompt until `forgetCaller`.
    func dropCaller(_ connection: UUID) async {
        callerAnswers[connection] = nil
        closingCallers.insert(connection)
        for candidate in order.compactMap({ pending[$0] }).filter({ $0.key.connection == connection }) {
            guard let entry = take(candidate.request.id) else { continue }
            await finish(entry, .failure(Self.cancelled(entry.request.site)))
        }
    }

    /// The connection ended (#547): every request it sent has returned; nothing of it is kept.
    func forgetCaller(_ connection: UUID) {
        callerAnswers[connection] = nil
        closingCallers.remove(connection)
    }

    /// Resolves the session's prompts (`approvalRequired`, cancelled) and forgets its allow-once sites and unverified
    /// callers' answers there.
    func dropSession(_ id: SessionID) async {
        allowOnce[id] = nil
        dropCallerAnswers { $0.key.session == id }
        loopbackCache[id] = nil
        for candidate in order.compactMap({ pending[$0] }).filter({ $0.key.session == id }) {
            guard let entry = take(candidate.request.id) else { continue }
            await finish(entry, .failure(Self.cancelled(entry.request.site)))
        }
    }

    /// Resolves the project's prompts (`approvalRequired`, cancelled) and forgets its allow-once sites.
    func dropProject(_ project: String) async {
        for session in Array(allowOnce.keys) {
            allowOnce[session]?[project] = nil
            if allowOnce[session]?.isEmpty == true { allowOnce[session] = nil }
        }
        dropCallerAnswers { $0.key.project == project }
        for candidate in order.compactMap({ pending[$0] }).filter({ $0.request.project == project }) {
            guard let entry = take(candidate.request.id) else { continue }
            await finish(entry, .failure(Self.cancelled(entry.request.site)))
        }
    }

    // MARK: - Internals

    private func callerAnswer(_ connection: UUID, session: SessionID, project: String, site: String) -> Bool? {
        callerAnswers[connection]?[CallerSite(session: session, project: project, site: site)]
    }

    private func dropCallerAnswers(where matches: ((key: CallerSite, value: Bool)) -> Bool) {
        for connection in Array(callerAnswers.keys) {
            callerAnswers[connection] = callerAnswers[connection]?.filter { !matches($0) }
            if callerAnswers[connection]?.isEmpty == true { callerAnswers[connection] = nil }
        }
    }

    /// The session's discovered loopback ports, cached for `loopbackCacheTTL` on the injected clock.
    private func loopbackPorts(_ session: SessionID) async -> Set<Int> {
        if let cached = loopbackCache[session] { return cached.ports }
        let ports = await discoveredLoopback(session)
        nextLoopbackToken += 1
        let token = nextLoopbackToken
        loopbackCache[session] = (token, ports)
        let clock = self.clock
        Task {
            try? await clock.sleep(for: Self.loopbackCacheTTL)
            self.expireLoopback(session, token: token)
        }
        return ports
    }

    private func expireLoopback(_ session: SessionID, token: Int) {
        if loopbackCache[session]?.token == token { loopbackCache[session] = nil }
    }

    /// What the prompt shows and every remote device receives: scheme, host, port and path only (no userinfo, query or
    /// fragment: they may hold tokens), cut to `maxDisplayURLBytes` at a scalar boundary. Nil when unparsable.
    static func displayURL(_ url: String) -> String? {
        guard let parts = URLComponents(string: url), let scheme = parts.scheme, let rawHost = parts.host, !rawHost.isEmpty else { return nil }
        let host = rawHost.lowercased()
        var text = scheme.lowercased() + "://" + (host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host)
        if let port = parts.port { text += ":\(port)" }
        text += parts.percentEncodedPath
        guard text.utf8.count > maxDisplayURLBytes else { return text }
        var cut = ""
        var bytes = 0
        for scalar in text.unicodeScalars {
            let width = String(scalar).utf8.count
            if bytes + width > maxDisplayURLBytes { break }
            cut.unicodeScalars.append(scalar)
            bytes += width
        }
        return cut
    }

    private func take(_ id: String) -> Pending? {
        guard let entry = pending.removeValue(forKey: id) else { return nil }
        pendingKeys[entry.key] = nil
        order.removeAll { $0 == id }
        entry.timeoutTask?.cancel()
        return entry
    }

    /// `entry` is already out of the table: resume everyone first (a slow publish must not delay callers), then
    /// announce the end. An entry whose request wasn't announced yet leaves that to the creator (`orphaned`).
    private func finish(_ entry: Pending, _ result: Result<Void, any Error>) async {
        if entry.creatorPending { orphaned[entry.request.id] = result }
        for waiter in entry.waiters.values { waiter.resume(with: result) }
        if entry.announced { await publish(.browserApprovalResolved(entry.request.id)) }
    }

    private func expire(_ id: String) async {
        guard let entry = take(id) else { return }
        await finish(entry, .failure(ProtocolError(code: .approvalRequired, message: "Approve \(entry.request.site) in Percolator")))
    }

    /// Suspends on the prompt. Same shape as `BrowserService.enterCdpLane`: registration is synchronous, so a cancel
    /// that arrives first has its `onCancel` hop (an actor job) run after the waiter is in the table and finds it.
    private func wait(on id: String, creator: Bool) async throws {
        nextWaiter += 1
        let waiter = nextWaiter
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if var entry = pending[id] {
                    // Only the creator's registration ends the orphan hand-off; a joiner never does.
                    if creator { entry.creatorPending = false }
                    entry.waiters[waiter] = continuation
                    pending[id] = entry
                } else if var entry = settling[id] {
                    if creator { entry.creatorPending = false }
                    entry.waiters[waiter] = continuation
                    settling[id] = entry
                } else if creator, let outcome = orphaned.removeValue(forKey: id) {
                    continuation.resume(with: outcome)
                } else {
                    continuation.resume(throwing: ProtocolError(code: .approvalRequired, message: "Approval is no longer pending"))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id, waiter) }
        }
    }

    private func startTimeout(_ id: String) -> Task<Void, Never> {
        let clock = self.clock
        let timeout = self.timeout
        return Task {
            try? await clock.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await self.expire(id)
        }
    }

    private func cancelWaiter(_ id: String, _ waiter: Int) async {
        // Answered and persisting: only this waiter leaves; the answer still finishes the prompt.
        if var entry = settling[id], let continuation = entry.waiters.removeValue(forKey: waiter) {
            settling[id] = entry
            continuation.resume(throwing: CancellationError())
            return
        }
        guard var entry = pending[id], let continuation = entry.waiters.removeValue(forKey: waiter) else { return }
        pending[id] = entry
        continuation.resume(throwing: CancellationError())
        guard entry.waiters.isEmpty, !entry.creatorPending, let removed = take(id) else { return }
        await finish(removed, .failure(CancellationError()))
    }

    private static func denied(_ site: String) -> ProtocolError {
        ProtocolError(code: .siteDenied, message: "\(site) is blocked for this project")
    }

    private static func cancelled(_ site: String) -> ProtocolError {
        ProtocolError(code: .approvalRequired, message: "Approval for \(site) was cancelled")
    }

    private static var noSuchApproval: ProtocolError {
        ProtocolError(code: .notFound, message: "No such approval")
    }

    /// Other saved sites whose Deny also binds a private `site` (ADR 0024): the broader registrable site and, for
    /// loopback, its aliases. Their Allow never covers it.
    private static func denyingSites(_ url: String, site: String) -> [String] {
        let aliases = site == "localhost" ? ["127.0.0.1", "::1"] : []
        return ([PublicSuffix.site(forURL: url)].compactMap { $0 } + aliases).filter { $0 != site }
    }

    /// Not on this Mac or a private network (ADR 0024).
    private static func isPublic(_ url: String) -> Bool {
        guard let host = URLComponents(string: url)?.host else { return false }
        return PrivateHost.key(forHost: host) == nil
    }

    /// The port of a `localhost`/`127.0.0.1`/`::1` URL (scheme default when absent), else nil.
    private static func loopbackPort(_ url: String) -> Int? {
        guard let parts = URLComponents(string: url), let host = parts.host?.lowercased() else { return nil }
        guard ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) else { return nil }
        return parts.port ?? (parts.scheme?.lowercased() == "https" ? 443 : 80)
    }
}

extension BrowserApprovals {
    /// The discovered-loopback lookup over port discovery: a one-shot subscription (one `lsof` scan; polling stops again
    /// when it ends) read as the set of ports the session's dev servers listen on.
    static func discoveredLoopback(via ports: any PortSubscribing) -> @Sendable (SessionID) async -> Set<Int> {
        { session in
            let subscription = await ports.subscribe(session)
            await ports.unsubscribe(subscription.id)
            return Set(subscription.snapshot.servers.map(\.port))
        }
    }
}
