import Foundation
import PercolatorProtocol

/// Per-site approval for an agent's browser tools (#321): decides whether `(session, url)` may be acted on from the
/// project's grants, and otherwise asks the person (one prompt per (session, site), shared by concurrent callers).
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
    private let clock: any Clock<Duration>
    private let timeout: Duration
    /// Test seam: awaited by `answer` right before an allow/deny is persisted.
    private let beforePersist: (@Sendable () async -> Void)?

    private var pending: [String: Pending] = [:]
    private var pendingKeys: [Key: String] = [:]
    private var order: [String] = []
    /// session -> project -> sites (the project lets `dropProject` forget them).
    private var allowOnce: [SessionID: [String: Set<String>]] = [:]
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
         clock: any Clock<Duration> = ContinuousClock(), timeout: Duration = BrowserApprovals.defaultTimeout,
         beforePersist: (@Sendable () async -> Void)? = nil) {
        self.store = store
        self.publish = publish
        self.notify = notify
        self.discoveredLoopback = discoveredLoopback
        self.clock = clock
        self.timeout = timeout
        self.beforePersist = beforePersist
    }

    var pendingCount: Int { pending.count }
    /// Test seam: callers suspended on a prompt.
    var waiterCount: Int { [pending, settling].reduce(0) { $1.values.reduce($0) { $0 + $1.waiters.count } } }

    /// Every still-pending prompt in arrival order, announced or not (replayed to a connection that joins late). One whose
    /// `requested` is still being published may be in neither the welcome snapshot nor the live stream for that
    /// connection, so it is included; the client dedupes by id.
    func pendingRequests() -> [BrowserApprovalRequest] {
        order.compactMap { pending[$0]?.request }
    }

    /// Returns when `url`'s site may be acted on, or throws `siteDenied` / `approvalRequired` / `CancellationError`.
    func authorize(session: SessionID, tab: BrowserTabID?, project: String, url: String) async throws {
        try Task.checkCancellation()
        guard let site = PublicSuffix.site(forURL: url) else {
            throw ProtocolError(code: .invalidRequest, message: "Not a browsable URL")
        }
        if let port = Self.loopbackPort(url), await loopbackPorts(session).contains(port) { return }
        var decision: BrowserSiteDecision?
        var firstGrant = false
        while true {
            let epoch = answerEpoch
            decision = await store.decision(project: project, site: site)
            firstGrant = decision == nil ? !(await store.hasGrants(project: project)) : false
            if epoch == answerEpoch { break }
        }
        try Task.checkCancellation()
        // No suspension from here to the waiter's registration.
        switch decision {
        case .deny: throw Self.denied(site)
        case .allow: return
        case nil: break
        }
        if allowOnce[session]?[project]?.contains(site) == true { return }
        let key = Key(session: session, site: site)
        if let id = pendingKeys[key] {
            try await wait(on: id, creator: false)
            return
        }
        guard pending.values.filter({ $0.key.session == session }).count < Self.maxPendingPerSession else {
            throw ProtocolError(code: .approvalRequired,
                                message: "Too many pending approvals; answer or dismiss the open ones in Percolator")
        }
        let request = BrowserApprovalRequest(id: UUID().uuidString, sessionID: session, tabID: tab, project: project,
                                             site: site, url: Self.displayURL(url), firstGrant: firstGrant)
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

    /// Forgets every session's allow-once entry for `site` in `project` (the person revoked it).
    func dropAllowOnce(project: String, site: String) {
        for session in Array(allowOnce.keys) {
            allowOnce[session]?[project]?.remove(site)
            if allowOnce[session]?[project]?.isEmpty == true { allowOnce[session]?[project] = nil }
            if allowOnce[session]?.isEmpty == true { allowOnce[session] = nil }
        }
    }

    /// Resolves the session's prompts (`approvalRequired`, cancelled) and forgets its allow-once sites.
    func dropSession(_ id: SessionID) async {
        allowOnce[id] = nil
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
        for candidate in order.compactMap({ pending[$0] }).filter({ $0.request.project == project }) {
            guard let entry = take(candidate.request.id) else { continue }
            await finish(entry, .failure(Self.cancelled(entry.request.site)))
        }
    }

    // MARK: - Internals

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
