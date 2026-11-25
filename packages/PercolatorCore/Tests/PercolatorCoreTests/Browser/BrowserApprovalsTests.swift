import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

final class ApprovalRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Event] = []
    private var notes: [BrowserApprovalRequest] = []
    var events: [Event] { lock.withLock { all } }
    var notified: [BrowserApprovalRequest] { lock.withLock { notes } }
    var requested: [BrowserApprovalRequest] {
        events.compactMap { if case let .browserApprovalRequested(request) = $0 { request } else { nil } }
    }
    var resolved: [String] {
        events.compactMap { if case let .browserApprovalResolved(id) = $0 { id } else { nil } }
    }
    func record(_ event: Event) { lock.withLock { all.append(event) } }
    func note(_ request: BrowserApprovalRequest) { lock.withLock { notes.append(request) } }
}

actor ApprovalPublishGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var arrived = 0
    func pass() async {
        arrived += 1
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

final class ApprovalPortBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Set<Int> = []
    var ports: Set<Int> { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

private let s1 = SessionID(host: HostID(rawValue: "h"), local: "s1")
private let s2 = SessionID(host: HostID(rawValue: "h"), local: "s2")

struct ApprovalRig {
    let url = FileManager.default.temporaryDirectory.appending(path: "approvals-\(UUID().uuidString)").appending(path: "browser-grants.json")
    let clock = ManualClock()
    let recorder = ApprovalRecorder()
    let ports = ApprovalPortBox()
    let store: BrowserGrantStore
    let approvals: BrowserApprovals
    /// No gate holds `publish`/`notify`, so every prompt ends up in `notified` too.
    let notifies: Bool

    /// `gate` holds `requested` publishes, `resolvedGate` `resolved` ones, `notifyGate` notifications,
    /// `loopbackGate` the discovered-ports lookup and `persistGate` an answer's allow/deny write. An event is recorded
    /// before its gate, so a test can read its id.
    init(gate: ApprovalPublishGate? = nil, resolvedGate: ApprovalPublishGate? = nil, notifyGate: ApprovalPublishGate? = nil, loopbackGate: ApprovalPublishGate? = nil,
         persistGate: ApprovalPublishGate? = nil) {
        let store = BrowserGrantStore(url: url)
        self.store = store
        notifies = gate == nil && notifyGate == nil
        approvals = Self.make(store: store, clock: clock, recorder: recorder, ports: ports, gate: gate,
                              resolvedGate: resolvedGate, notifyGate: notifyGate, loopbackGate: loopbackGate, persistGate: persistGate)
    }

    static func make(store: BrowserGrantStore, clock: ManualClock, recorder: ApprovalRecorder, ports: ApprovalPortBox, gate: ApprovalPublishGate? = nil,
                     resolvedGate: ApprovalPublishGate? = nil, notifyGate: ApprovalPublishGate? = nil, loopbackGate: ApprovalPublishGate? = nil,
                     persistGate: ApprovalPublishGate? = nil) -> BrowserApprovals {
        BrowserApprovals(
            store: store,
            publish: { event in
                recorder.record(event)
                switch event {
                case .browserApprovalRequested: if let gate { await gate.pass() }
                case .browserApprovalResolved: if let resolvedGate { await resolvedGate.pass() }
                default: break
                }
            },
            notify: { request in
                recorder.note(request)
                if let notifyGate { await notifyGate.pass() }
            },
            discoveredLoopback: { _ in
                if let loopbackGate { await loopbackGate.pass() }
                return ports.ports
            },
            clock: clock,
            beforePersist: { if let persistGate { await persistGate.pass() } })
    }

    func fresh() -> BrowserApprovals { Self.make(store: BrowserGrantStore(url: url), clock: clock, recorder: recorder, ports: ports) }
    func clean() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    func start(
        _ approvals: BrowserApprovals? = nil, session: SessionID = s1, project: String = "/p", url: String, caller: BrowserCaller = .agent
    ) -> Task<Void, any Error> {
        let target = approvals ?? self.approvals
        return Task { try await target.authorize(session: session, tab: nil, project: project, url: url, caller: caller) }
    }

    /// Waits until `count` callers are suspended on prompts.
    func waiters(_ count: Int, _ approvals: BrowserApprovals? = nil) async throws {
        let target = approvals ?? self.approvals
        while await target.waiterCount < count { try Task.checkCancellation(); await Task.yield() }
    }

    /// Waits until `count` prompts are open AND announced (requested recorded, and notified when nothing gates it). The
    /// timeout timer starts at entry creation, before the announcement, so sleepers alone are no barrier.
    func announced(_ count: Int) async throws {
        await clock.waitForSleepers(count)
        try await eventually {
            recorder.requested.count - recorder.resolved.count >= count && (!notifies || recorder.notified.count >= recorder.requested.count)
        }
    }

    func eventually(_ condition: () -> Bool) async throws {
        while !condition() { try Task.checkCancellation(); await Task.yield() }
    }
}

private func protocolError(_ body: () async throws -> Void) async -> ProtocolError? {
    do { try await body(); return nil } catch { return error as? ProtocolError }
}

/// Cancellation-propagating, so `.timeLimit` can end a test that waits on a stuck task.
private func code(_ task: Task<Void, any Error>) async -> ProtocolError.Code? {
    await withTaskCancellationHandler {
        do { try await task.value; return nil } catch { return (error as? ProtocolError)?.code }
    } onCancel: { task.cancel() }
}

/// Records when (and how) a task ended, without blocking the test on it.
private final class Ended: @unchecked Sendable {
    private let lock = NSLock()
    private var state: (code: ProtocolError.Code?, cancelled: Bool)?
    var finished: Bool { lock.withLock { state != nil } }
    var code: ProtocolError.Code? { lock.withLock { state?.code } }
    var wasCancelled: Bool { lock.withLock { state?.cancelled ?? false } }
    init(_ task: Task<Void, any Error>) {
        Task {
            let outcome: (ProtocolError.Code?, Bool)
            do { try await task.value; outcome = (nil, false) } catch { outcome = ((error as? ProtocolError)?.code, error is CancellationError) }
            lock.withLock { state = outcome }
        }
    }
}

/// Lets other tasks run; for asserting that something did NOT progress (no real sleeps).
private func settle() async { for _ in 0..<200 { await Task.yield() } }

private func protocolCode(_ body: () async throws -> Void) async -> ProtocolError.Code? {
    do { try await body(); return nil } catch { return (error as? ProtocolError)?.code }
}

@Suite(.timeLimit(.minutes(1))) struct BrowserApprovalsTests {
    @Test(.timeLimit(.minutes(1)))
    func allowPersistsAndNextAuthorizeDoesNotPrompt() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://www.example.com/x")
        try await rig.announced(1)
        let request = try #require(rig.recorder.requested.first)
        #expect(request.site == "example.com" && request.project == "/p" && request.sessionID == s1)
        try await rig.approvals.answer(requestID: request.id, .allow)
        try await finish(task)
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://example.com/y")
        #expect(rig.recorder.requested.count == 1)
        #expect(await rig.approvals.pendingCount == 0)
        #expect(rig.recorder.resolved == [request.id])
        #expect(rig.clock.sleeperCount == 0)
        // Persisted: a new BrowserApprovals over the same file doesn't prompt either.
        try await rig.fresh().authorize(session: s2, tab: nil, project: "/p", url: "https://example.com")
        #expect(rig.recorder.requested.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func denyPersistsThenSiteDenied() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://evil.test/")
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .deny)
        #expect(await code(task) == .siteDenied)
        #expect(await protocolCode { try await rig.approvals.authorize(session: s2, tab: nil, project: "/p", url: "https://evil.test") } == .siteDenied)
        #expect(await rig.store.decision(project: "/p", site: "evil.test") == .deny)
        #expect(rig.recorder.requested.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func denyResumesAllCoalescedWaiters() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(url: "https://evil.test/a")
        try await rig.announced(1)
        let second = rig.start(url: "https://evil.test/b")
        let third = rig.start(url: "https://sub.evil.test/c")
        try await rig.waiters(3)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .deny)
        #expect(await code(first) == .siteDenied)
        #expect(await code(second) == .siteDenied)
        #expect(await code(third) == .siteDenied)
        #expect(rig.recorder.requested.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func allowOnceIsPerSessionAndNeverPersisted() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .allowOnce)
        try await finish(task)
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://example.com/again")
        #expect(rig.recorder.requested.count == 1)
        #expect(await rig.store.decision(project: "/p", site: "example.com") == nil)
        // Another session prompts again.
        let other = rig.start(session: s2, url: "https://example.com")
        try await rig.announced(1)
        #expect(rig.recorder.requested.count == 2)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.last).id, .allowOnce)
        try await finish(other)
        // A fresh BrowserApprovals forgets allow-once.
        let fresh = rig.fresh()
        let again = rig.start(fresh, url: "https://example.com")
        try await rig.announced(1)
        #expect(rig.recorder.requested.count == 3)
        try await fresh.answer(requestID: #require(rig.recorder.requested.last).id, .allowOnce)
        try await finish(again)
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentAuthorizeForOneSessionAndSiteShareOnePrompt() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(url: "https://example.com/a")
        let second = rig.start(url: "https://www.example.com/b")
        try await rig.announced(1)
        try await rig.waiters(2)
        #expect(rig.recorder.requested.count == 1 && rig.recorder.notified.count == 1)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .allow)
        try await finish(first)
        try await finish(second)
        #expect(await rig.approvals.pendingCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func differentSitesPromptSeparately() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(url: "https://a.com")
        let second = rig.start(url: "https://b.com")
        try await rig.announced(2)
        try await rig.waiters(2)
        #expect(Set(rig.recorder.requested.map { $0.site }) == ["a.com", "b.com"])
        #expect(await rig.approvals.pendingRequests().count == 2)
        for request in rig.recorder.requested { try await rig.approvals.answer(requestID: request.id, .allow) }
        try await finish(first)
        try await finish(second)
    }

    @Test(.timeLimit(.minutes(1)))
    func pendingRequestsKeepArrivalOrder() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let a = rig.start(url: "https://a.com")
        try await rig.announced(1)
        let b = rig.start(url: "https://b.com")
        try await rig.announced(2)
        let c = rig.start(url: "https://c.com")
        try await rig.announced(3)
        #expect(await rig.approvals.pendingRequests().map { $0.site } == ["a.com", "b.com", "c.com"])
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .allowOnce)
        #expect(await rig.approvals.pendingRequests().map { $0.site } == ["b.com", "c.com"])
        for task in [a, b, c] { task.cancel() }
        for task in [a, b, c] { _ = await task.result }
    }

    @Test(.timeLimit(.minutes(1)))
    func firstAnswerWins() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        try await rig.announced(1)
        let id = try #require(rig.recorder.requested.first).id
        try await rig.approvals.answer(requestID: id, .allow)
        #expect(await protocolCode { try await rig.approvals.answer(requestID: id, .deny) } == .notFound)
        try await finish(task)
        #expect(await rig.store.decision(project: "/p", site: "example.com") == .allow)
    }

    @Test(.timeLimit(.minutes(1)))
    func unknownRequestIsNotFound() async {
        let rig = ApprovalRig(); defer { rig.clean() }
        #expect(await protocolCode { try await rig.approvals.answer(requestID: "nope", .allow) } == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func redirectToANewSitePromptsAgain() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        await rig.store.set(project: "/p", site: "a.com", .allow)
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://a.com")
        #expect(rig.recorder.requested.isEmpty)
        let task = rig.start(url: "https://b.com")
        try await rig.announced(1)
        #expect(rig.recorder.requested.map { $0.site } == ["b.com"])
        task.cancel()
        _ = await task.result
    }

    @Test(.timeLimit(.minutes(1)))
    func grantCoversTheWholeSiteNotTheOrigin() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        await rig.store.set(project: "/p", site: "example.com", .allow)
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://www.example.com/x")
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://login.example.com:8443/")
        #expect(rig.recorder.requested.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func timeoutThrowsApprovalRequiredAndLeavesNothingBehind() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        #expect(BrowserApprovals.defaultTimeout <= .seconds(30))
        let task = rig.start(url: "https://example.com")
        try await rig.announced(1)
        #expect(rig.recorder.notified.count == 1)
        rig.clock.advance(by: BrowserApprovals.defaultTimeout)
        #expect(await code(task) == .approvalRequired)
        try await rig.eventually { rig.recorder.resolved.count == 1 }
        #expect(await rig.approvals.pendingCount == 0)
        #expect(rig.recorder.notified.count == 1)
        #expect(rig.clock.sleeperCount == 0)
        #expect(await rig.store.decision(project: "/p", site: "example.com") == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func answerRacingTheTimeoutResolvesExactlyOnce() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        try await rig.announced(1)
        let id = try #require(rig.recorder.requested.first).id
        rig.clock.advance(by: BrowserApprovals.defaultTimeout)
        let answerCode = await protocolCode { try await rig.approvals.answer(requestID: id, .allow) }
        let taskCode = await code(task)
        if answerCode == nil {
            #expect(taskCode == nil)
        } else {
            #expect(answerCode == .notFound && taskCode == .approvalRequired)
        }
        try await rig.eventually { !rig.recorder.resolved.isEmpty }
        #expect(rig.recorder.resolved == [id])
        #expect(await rig.approvals.pendingCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingTheOnlyWaiterRemovesThePrompt() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        try await rig.announced(1)
        task.cancel()
        do { try await finish(task); Issue.record("expected cancellation") } catch { #expect(error is CancellationError) }
        try await rig.eventually { rig.recorder.resolved.count == 1 }
        #expect(await rig.approvals.pendingCount == 0)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingOneOfTwoWaitersKeepsThePromptForTheOther() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(url: "https://example.com/a")
        try await rig.announced(1)
        let second = rig.start(url: "https://example.com/b")
        try await rig.waiters(2)
        first.cancel()
        _ = await first.result
        try await rig.waiters(1)
        #expect(await rig.approvals.pendingCount == 1 && rig.recorder.resolved.isEmpty)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .allowOnce)
        try await finish(second)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWaiterCancelledBeforeItRegistersNeverPrompts() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        task.cancel()
        do { try await finish(task); Issue.record("expected cancellation") } catch { #expect(error is CancellationError) }
        #expect(await rig.approvals.pendingCount == 0 && rig.recorder.requested.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelWhileThePromptIsBeingPublishedRemovesIt() async throws {
        let gate = ApprovalPublishGate()
        let rig = ApprovalRig(gate: gate); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        while await gate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        task.cancel()
        await gate.open()
        do { try await finish(task); Issue.record("expected cancellation") } catch { #expect(error is CancellationError) }
        try await rig.eventually { rig.recorder.resolved.count == 1 }
        #expect(await rig.approvals.pendingCount == 0)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func dropSessionResolvesOnlyThatSessionsPromptAndForgetsAllowOnce() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(session: s1, url: "https://example.com")
        try await rig.announced(1)
        let second = rig.start(session: s2, url: "https://example.com")
        try await rig.announced(2)
        await rig.approvals.dropSession(s1)
        #expect(await code(first) == .approvalRequired)
        #expect(await rig.approvals.pendingCount == 1)
        #expect(rig.recorder.resolved == [rig.recorder.requested[0].id])
        try await rig.approvals.answer(requestID: rig.recorder.requested[1].id, .allowOnce)
        try await finish(second)
        await rig.approvals.dropSession(s2)
        let again = rig.start(session: s2, url: "https://example.com")
        try await rig.announced(1)
        #expect(rig.recorder.requested.count == 3)
        again.cancel()
        _ = await again.result
    }

    @Test(.timeLimit(.minutes(1)))
    func loopbackPortsTheSessionDiscoveredAreAllowed() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        rig.ports.ports = [5173]
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:5173/app")
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://127.0.0.1:5173/")
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://[::1]:5173/")
        #expect(rig.recorder.requested.isEmpty)
        let task = rig.start(url: "http://localhost:3000/")
        try await rig.announced(1)
        #expect(rig.recorder.requested.count == 1)
        task.cancel()
        _ = await task.result
    }

    @Test(.timeLimit(.minutes(1)))
    func oneApprovalCoversEveryLoopbackAliasAndPort() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "http://127.0.0.1:4777/job")
        try await rig.announced(1)
        let request = try #require(rig.recorder.requested.first)
        #expect(request.site == "localhost")
        try await rig.approvals.answer(requestID: request.id, .allow)
        try await finish(task)
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:3000/")
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://[::1]/")
        #expect(rig.recorder.requested.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPrivateHostApprovalNeverCoversAnotherHost() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(url: "http://nas.tail123.ts.net/")
        try await rig.announced(1)
        #expect(rig.recorder.requested[0].site == "nas.tail123.ts.net")
        try await rig.approvals.answer(requestID: rig.recorder.requested[0].id, .allow)
        try await finish(first)
        let second = rig.start(url: "http://db.tail123.ts.net/")
        try await rig.announced(1)
        #expect(rig.recorder.requested.last?.site == "db.tail123.ts.net")
        second.cancel()
        _ = await second.result
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        ("tail123.ts.net", "http://nas.tail123.ts.net/"),
        ("127.0.0.1", "http://localhost:3000/"),
        ("::1", "http://127.0.0.1/"),
        ("localhost", "http://[::1]:8080/"),
        ("b.lan", "http://a.b.lan/"),
    ])
    func aSavedBroaderOrAliasDenyStillBinds(saved: String, url: String) async {
        let rig = ApprovalRig(); defer { rig.clean() }
        await rig.store.set(project: "/p", site: saved, .deny)
        #expect(await protocolCode { try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: url) } == .siteDenied)
        #expect(rig.recorder.requested.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        ("tail123.ts.net", "http://nas.tail123.ts.net/"),
        ("127.0.0.1", "http://localhost:3000/"),
    ])
    func aSavedBroaderOrAliasAllowAsksAgain(saved: String, url: String) async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        await rig.store.set(project: "/p", site: saved, .allow)
        let task = rig.start(url: url)
        try await rig.announced(1)
        #expect(rig.recorder.requested.count == 1)
        task.cancel()
        _ = await task.result
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["localhost", "127.0.0.1"])
    func aSavedDenyBindsDiscoveredDevServerPorts(saved: String) async {
        let rig = ApprovalRig(); defer { rig.clean() }
        rig.ports.ports = [5173]
        await rig.store.set(project: "/p", site: saved, .deny)
        #expect(await protocolCode {
            try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:5173/")
        } == .siteDenied)
    }

    @Test(.timeLimit(.minutes(1)))
    func firstGrantIsTrueUntilTheProjectHasOne() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(url: "https://a.com")
        try await rig.announced(1)
        #expect(rig.recorder.requested[0].firstGrant)
        try await rig.approvals.answer(requestID: rig.recorder.requested[0].id, .allow)
        try await finish(first)
        let second = rig.start(url: "https://b.com")
        try await rig.announced(1)
        #expect(rig.recorder.requested[1].firstGrant == false)
        second.cancel()
        _ = await second.result
    }

    @Test(.timeLimit(.minutes(1)))
    func unusableURLThrowsInvalidRequestWithoutPublishing() async {
        let rig = ApprovalRig(); defer { rig.clean() }
        #expect(await protocolCode { try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "ftp://x") } == .invalidRequest)
        #expect(rig.recorder.events.isEmpty && rig.recorder.notified.isEmpty)
    }

    // MARK: - Pairing, timeout start, cleanup

    /// Starts the creator on a gated publish plus a joiner for the same prompt; returns once the joiner waits.
    private func gatedCreatorAndJoiner(_ rig: ApprovalRig, _ gate: ApprovalPublishGate) async throws -> (creator: Task<Void, any Error>, joiner: Task<Void, any Error>, id: String) {
        let creator = rig.start(url: "https://example.com/a")
        while await gate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        let id = try #require(rig.recorder.requested.first).id
        let joiner = rig.start(url: "https://example.com/b")
        try await rig.waiters(1)
        return (creator, joiner, id)
    }

    @Test(.timeLimit(.minutes(1)))
    func joinerCancelledWhileCreatorPublishesLeavesThePromptForTheCreator() async throws {
        let gate = ApprovalPublishGate()
        let rig = ApprovalRig(gate: gate); defer { rig.clean() }
        let (creator, joiner, id) = try await gatedCreatorAndJoiner(rig, gate)
        let creatorEnded = Ended(creator)
        joiner.cancel()
        #expect(await code(joiner) == nil)
        await settle()
        #expect(await rig.approvals.pendingCount == 1 && rig.recorder.resolved.isEmpty)
        await gate.open()
        try await creatorSettled(rig, creatorEnded)
        await settle()
        #expect(!creatorEnded.finished)
        #expect(await rig.approvals.waiterCount == 1)
        try await rig.approvals.answer(requestID: id, .allow)
        try await rig.eventually { creatorEnded.finished }
        #expect(creatorEnded.code == nil && !creatorEnded.wasCancelled)
        #expect(rig.recorder.requested.count == 1 && rig.recorder.resolved == [id])
        creator.cancel()
    }

    @Test(.timeLimit(.minutes(1)))
    func answerWhileCreatorPublishesSucceedsForBothAndResolvesOnce() async throws {
        let gate = ApprovalPublishGate()
        let rig = ApprovalRig(gate: gate); defer { rig.clean() }
        let (creator, joiner, id) = try await gatedCreatorAndJoiner(rig, gate)
        try await rig.approvals.answer(requestID: id, .allow)
        await gate.open()
        let creatorEnded = Ended(creator)
        let joinerEnded = Ended(joiner)
        try await rig.eventually { creatorEnded.finished && joinerEnded.finished }
        #expect(creatorEnded.code == nil && !creatorEnded.wasCancelled)
        #expect(joinerEnded.code == nil && !joinerEnded.wasCancelled)
        #expect(rig.recorder.requested.count == 1 && rig.recorder.resolved == [id])
        #expect(await rig.approvals.pendingCount == 0)
    }

    /// Until the creator is either suspended on the prompt or done (a failing creator must not hang the test).
    private func creatorSettled(_ rig: ApprovalRig, _ ended: Ended) async throws {
        while !ended.finished, await rig.approvals.waiterCount < 1 { try Task.checkCancellation(); await Task.yield() }
    }

    /// #413: the answer took the prompt and is still persisting when the creator, back from `notify`, registers: it
    /// waits for the answer instead of failing "no longer pending", resumes only after the grant is written, and the
    /// announced prompt is resolved exactly once.
    @Test(.timeLimit(.minutes(1)))
    func answerPersistingWhileCreatorNotifiesHandsTheCreatorItsOutcome() async throws {
        let notifyGate = ApprovalPublishGate()
        let persistGate = ApprovalPublishGate()
        let rig = ApprovalRig(notifyGate: notifyGate, persistGate: persistGate); defer { rig.clean() }
        let creator = rig.start(url: "https://example.com/x")
        let creatorEnded = Ended(creator)
        while await notifyGate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        let id = try #require(rig.recorder.requested.first).id
        let answer = Task { try await rig.approvals.answer(requestID: id, .allow) }
        while await persistGate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        #expect(await rig.approvals.pendingCount == 0)
        await notifyGate.open()
        try await creatorSettled(rig, creatorEnded)
        #expect(!creatorEnded.finished, "the creator waits for the persisting answer")
        #expect(await rig.store.decision(project: "/p", site: "example.com") == nil)
        await persistGate.open()
        try await finish(answer)
        #expect(await code(creator) == nil)
        #expect(await rig.store.decision(project: "/p", site: "example.com") == .allow)
        #expect(rig.recorder.requested.count == 1 && rig.recorder.resolved == [id])
        #expect(await rig.approvals.waiterCount == 0 && rig.clock.sleeperCount == 0)
    }

    /// A creator cancelled while the answer persists ends at once; the answer still writes and resolves exactly once.
    @Test(.timeLimit(.minutes(1)))
    func creatorCancelledWhileTheAnswerPersistsEndsAtOnce() async throws {
        let notifyGate = ApprovalPublishGate()
        let persistGate = ApprovalPublishGate()
        let rig = ApprovalRig(notifyGate: notifyGate, persistGate: persistGate); defer { rig.clean() }
        let creator = rig.start(url: "https://example.com/x")
        let creatorEnded = Ended(creator)
        while await notifyGate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        let id = try #require(rig.recorder.requested.first).id
        let answer = Task { try await rig.approvals.answer(requestID: id, .allow) }
        while await persistGate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        await notifyGate.open()
        try await creatorSettled(rig, creatorEnded)
        creator.cancel()
        try await rig.eventually { creatorEnded.finished }
        #expect(creatorEnded.wasCancelled)
        #expect(await rig.approvals.waiterCount == 0)
        await persistGate.open()
        try await finish(answer)
        #expect(await rig.store.decision(project: "/p", site: "example.com") == .allow)
        #expect(rig.recorder.resolved == [id])
    }

    /// #413, before the announcement: a deny persisting while the creator is still publishing `requested` reaches the
    /// creator as `siteDenied`, and that `requested` still gets exactly one `resolved`.
    @Test(.timeLimit(.minutes(1)))
    func denyPersistingWhileCreatorPublishesHandsTheCreatorItsOutcome() async throws {
        let gate = ApprovalPublishGate()
        let persistGate = ApprovalPublishGate()
        let rig = ApprovalRig(gate: gate, persistGate: persistGate); defer { rig.clean() }
        let creator = rig.start(url: "https://evil.test/")
        let creatorEnded = Ended(creator)
        while await gate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        let id = try #require(rig.recorder.requested.first).id
        let answer = Task { try await rig.approvals.answer(requestID: id, .deny) }
        while await persistGate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        await gate.open()
        try await creatorSettled(rig, creatorEnded)
        #expect(!creatorEnded.finished, "the creator waits for the persisting answer")
        #expect(rig.recorder.resolved.isEmpty)
        await persistGate.open()
        try await finish(answer)
        #expect(await code(creator) == .siteDenied)
        #expect(await rig.store.decision(project: "/p", site: "evil.test") == .deny)
        #expect(rig.recorder.requested.count == 1 && rig.recorder.resolved == [id])
        #expect(rig.recorder.notified.isEmpty, "never notified: the prompt was answered before its announcement finished")
    }

    @Test(.timeLimit(.minutes(1)))
    func dropSessionWhileCreatorPublishesResolvesOnce() async throws {
        let gate = ApprovalPublishGate()
        let rig = ApprovalRig(gate: gate); defer { rig.clean() }
        let (creator, joiner, id) = try await gatedCreatorAndJoiner(rig, gate)
        await rig.approvals.dropSession(s1)
        await gate.open()
        #expect(await code(creator) == .approvalRequired)
        #expect(await code(joiner) == .approvalRequired)
        #expect(rig.recorder.requested.count == 1 && rig.recorder.resolved == [id])
        #expect(await rig.approvals.pendingCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func timeoutRunsFromEntryCreationWhilePublishIsBlocked() async throws {
        let gate = ApprovalPublishGate()
        let rig = ApprovalRig(gate: gate); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        let ended = Ended(task)
        while await gate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        await rig.clock.waitForSleepers(1)
        #expect(rig.clock.sleeperCount == 1)
        rig.clock.advance(by: BrowserApprovals.defaultTimeout)
        while await rig.approvals.pendingCount > 0 { try Task.checkCancellation(); await Task.yield() }
        await gate.open()
        try await rig.eventually { ended.finished && !rig.recorder.resolved.isEmpty }
        #expect(ended.code == .approvalRequired)
        let id = try #require(rig.recorder.requested.first).id
        #expect(rig.recorder.resolved == [id])
        task.cancel()
    }

    @Test(.timeLimit(.minutes(1)))
    func timeoutRunsFromEntryCreationWhileNotifyIsBlocked() async throws {
        let notifyGate = ApprovalPublishGate()
        let rig = ApprovalRig(notifyGate: notifyGate); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        let ended = Ended(task)
        while await notifyGate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        await rig.clock.waitForSleepers(1)
        #expect(rig.clock.sleeperCount == 1)
        rig.clock.advance(by: BrowserApprovals.defaultTimeout)
        try await rig.eventually { !rig.recorder.resolved.isEmpty }
        let id = try #require(rig.recorder.requested.first).id
        #expect(rig.recorder.resolved == [id])
        await notifyGate.open()
        try await rig.eventually { ended.finished }
        #expect(ended.code == .approvalRequired)
        #expect(rig.recorder.resolved == [id])
        task.cancel()
    }

    @Test(.timeLimit(.minutes(1)))
    func dropProjectResolvesOnlyThatProjectsPrompts() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(project: "/p", url: "https://a.com")
        try await rig.announced(1)
        let second = rig.start(project: "/q", url: "https://b.com")
        try await rig.announced(2)
        try await rig.waiters(2)
        await rig.approvals.dropProject("/p")
        #expect(await code(first) == .approvalRequired)
        #expect(await rig.approvals.pendingCount == 1)
        let remaining = try #require(rig.recorder.requested.first { $0.project == "/q" })
        #expect(rig.recorder.resolved == [rig.recorder.requested.first { $0.project == "/p" }!.id])
        try await rig.approvals.answer(requestID: remaining.id, .allow)
        #expect(await code(second) == nil)
        #expect(rig.recorder.resolved.count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func dropProjectForgetsItsAllowOnceSites() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let first = rig.start(url: "https://example.com")
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .allowOnce)
        #expect(await code(first) == nil)
        // Another project's allow-once for the same session stays.
        let other = rig.start(project: "/q", url: "https://other.com")
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.last).id, .allowOnce)
        #expect(await code(other) == nil)
        await rig.approvals.dropProject("/p")
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/q", url: "https://other.com")
        #expect(rig.recorder.requested.count == 2)
        let again = rig.start(url: "https://example.com")
        try await rig.eventually { rig.recorder.requested.count >= 3 }
        #expect(rig.recorder.requested.count == 3)
        again.cancel()
        _ = await again.result
    }

    @Test(.timeLimit(.minutes(1)))
    func waitersCompleteWhileThePublishOfResolvedIsBlocked() async throws {
        let resolvedGate = ApprovalPublishGate()
        let rig = ApprovalRig(resolvedGate: resolvedGate); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        try await rig.announced(1)
        try await rig.waiters(1)
        let ended = Ended(task)
        let id = try #require(rig.recorder.requested.first).id
        let answering = Task { try await rig.approvals.answer(requestID: id, .allow) }
        while await resolvedGate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        try await rig.eventually { ended.finished }
        #expect(ended.code == nil)
        await resolvedGate.open()
        try await finish(answering)
        task.cancel()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCallerCancelledDuringTheLookupNeverPrompts() async throws {
        let loopbackGate = ApprovalPublishGate()
        let rig = ApprovalRig(loopbackGate: loopbackGate); defer { rig.clean() }
        let task = rig.start(url: "http://localhost:3000/")
        while await loopbackGate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        task.cancel()
        await loopbackGate.open()
        do { try await finish(task); Issue.record("expected cancellation") } catch { #expect(error is CancellationError) }
        #expect(rig.recorder.requested.isEmpty && rig.recorder.notified.isEmpty && rig.recorder.events.isEmpty)
        #expect(await rig.approvals.pendingCount == 0)
    }

    // MARK: - Replay and revoke

    @Test(.timeLimit(.minutes(1)))
    func pendingRequestsIncludeAPromptStillBeingPublished() async throws {
        let gate = ApprovalPublishGate()
        let rig = ApprovalRig(gate: gate); defer { rig.clean() }
        let task = rig.start(url: "https://example.com")
        while await gate.arrived < 1 { try Task.checkCancellation(); await Task.yield() }
        let id = try #require(rig.recorder.requested.first).id
        #expect(await rig.approvals.pendingRequests().map(\.id) == [id])
        await gate.open()
        try await rig.waiters(1)
        #expect(await rig.approvals.pendingRequests().map(\.id) == [id])
        task.cancel()
        _ = await task.result
    }

    @Test(.timeLimit(.minutes(1)))
    func dropAllowOnceForgetsEverySessionsEntryForThatSiteOnly() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        for (session, url) in [(s1, "https://example.com"), (s2, "https://example.com"), (s1, "https://other.com")] {
            let task = rig.start(session: session, url: url)
            try await rig.announced(1)
            try await rig.approvals.answer(requestID: #require(rig.recorder.requested.last).id, .allowOnce)
            try await finish(task)
        }
        await rig.approvals.dropAllowOnce(project: "/p", site: "example.com")
        let count = rig.recorder.requested.count
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://other.com")
        #expect(rig.recorder.requested.count == count)
        for session in [s1, s2] {
            let again = rig.start(session: session, url: "https://example.com")
            try await rig.announced(1)
            #expect(rig.recorder.requested.last?.sessionID == session)
            try await rig.approvals.answer(requestID: #require(rig.recorder.requested.last).id, .deny)
            #expect(await code(again) == .siteDenied)
            await rig.store.revoke(project: "/p", site: "example.com")
        }
    }

    // MARK: - Daemon loopback lookup

    @Test(.timeLimit(.minutes(1)))
    func discoveredLoopbackViaPortDiscoverySkipsOnlyDiscoveredPorts() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let ports = HeldPorts()
        await ports.setInitial([HeldPorts.server(port: 5173)], for: s1)
        let approvals = BrowserApprovals(
            store: rig.store, publish: { rig.recorder.record($0) }, notify: { rig.recorder.note($0) },
            discoveredLoopback: BrowserApprovals.discoveredLoopback(via: ports), clock: rig.clock)
        try await approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:5173/app")
        #expect(rig.recorder.requested.isEmpty)
        #expect(await ports.allReleased, "the one-shot subscription is given back")
        let task = rig.start(approvals, url: "http://localhost:3000/")
        try await rig.announced(1)
        #expect(rig.recorder.requested.count == 1)
        task.cancel()
        _ = await task.result
    }

    // MARK: Review fixes (#321)

    private func writeUnusableGrants(_ rig: ApprovalRig, _ raw: String) throws {
        try FileManager.default.createDirectory(at: rig.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(raw.utf8).write(to: rig.url)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAllowHoldsForTheRunWhenTheGrantsFileIsUnusable() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let raw = #"{"version":9,"grants":{}}"#
        try writeUnusableGrants(rig, raw)
        let task = rig.start(url: "https://example.com/")
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .allow)
        try await finish(task)
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://example.com/again")
        try await rig.approvals.authorize(session: s2, tab: nil, project: "/p", url: "https://example.com/other-session")
        #expect(rig.recorder.requested.count == 1, "no second prompt")
        #expect(try Data(contentsOf: rig.url) == Data(raw.utf8))
        #expect(await !rig.store.isPersisted())
    }

    @Test(.timeLimit(.minutes(1)))
    func aDenyHoldsForTheRunWhenTheGrantsFileIsUnusable() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let raw = "garbage"
        try writeUnusableGrants(rig, raw)
        let task = rig.start(url: "https://evil.test/")
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: #require(rig.recorder.requested.first).id, .deny)
        #expect(await code(task) == .siteDenied)
        #expect(await protocolCode { try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://evil.test/x") } == .siteDenied)
        #expect(rig.recorder.requested.count == 1)
        #expect(try Data(contentsOf: rig.url) == Data(raw.utf8))
    }

    @Test(.timeLimit(.minutes(1)))
    func aFifthDistinctSitePromptFailsAtOnceWithoutPublishing() async throws {
        let rig = ApprovalRig(); defer { rig.clean() }
        let tasks = (1...4).map { rig.start(url: "https://site\($0).test/") }
        try await rig.announced(4)
        let outcome = await protocolError { try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://site5.test/") }
        #expect(outcome?.code == .approvalRequired)
        #expect(outcome?.message.contains("Too many pending approvals") == true)
        #expect(rig.recorder.requested.count == 4)
        #expect(await rig.approvals.pendingCount == 4)
        // Another session has its own budget; joining an open prompt is free.
        let joiner = rig.start(url: "https://site1.test/x")
        let other = rig.start(session: s2, url: "https://site5.test/")
        try await rig.announced(5)
        #expect(rig.recorder.requested.count == 5)
        for task in tasks + [joiner, other] { task.cancel() }
        for task in tasks + [joiner, other] { _ = await code(task) }
    }

    @Test(.timeLimit(.minutes(1)))
    func thePromptCarriesOnlySchemeHostPortAndPath() async throws {
        #expect(BrowserApprovals.displayURL("https://user:pw@Example.com:8443/a/b?token=secret#frag") == "https://example.com:8443/a/b")
        #expect(BrowserApprovals.displayURL("http://localhost:3000") == "http://localhost:3000")
        #expect(BrowserApprovals.displayURL("http://[::1]:80/x?q=1") == "http://[::1]:80/x")
        #expect(BrowserApprovals.displayURL("not a url") == nil)
        let rig = ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://u:p@example.com/p/q?secret=1#frag")
        try await rig.announced(1)
        #expect(rig.recorder.requested.first?.url == "https://example.com/p/q")
        task.cancel()
        _ = await code(task)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLongPathIsCutTo512BytesOfValidUTF8() {
        let url = BrowserApprovals.displayURL("https://example.com/" + String(repeating: "a", count: 600))
        #expect(url?.utf8.count == 512)
        // Non-ASCII reaches the cut percent-encoded; the cut itself walks scalars, never splitting one.
        let encoded = BrowserApprovals.displayURL("https://example.com/" + String(repeating: "\u{00E9}", count: 300))
        #expect((encoded?.utf8.count ?? 0) <= 512)
        #expect(encoded.map { String(decoding: Array($0.utf8), as: UTF8.self) == $0 } == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func theDiscoveredPortsLookupIsCachedForTwoSeconds() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            var count: Int { lock.withLock { value } }
            func bump() { lock.withLock { value += 1 } }
        }
        let rig = ApprovalRig(); defer { rig.clean() }
        let counter = Counter()
        let approvals = BrowserApprovals(
            store: rig.store, publish: { _ in }, notify: { _ in }, discoveredLoopback: { _ in counter.bump(); return [3000] }, clock: rig.clock)
        try await approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:3000/")
        try await approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:3000/b")
        #expect(counter.count == 1)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(1))
        try await approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:3000/c")
        #expect(counter.count == 1, "still within 2 s")
        rig.clock.advance(by: .seconds(1))
        while counter.count < 2 {
            try Task.checkCancellation()
            try await approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:3000/d")
            await Task.yield()
        }
        #expect(counter.count == 2)
    }
}
