import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Thread-safe log of the events the approvals publish.
final class ApprovalPublished: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Event] = []
    func record(_ event: Event) { lock.withLock { all.append(event) } }
    var requested: [BrowserApprovalRequest] {
        lock.withLock { all }.compactMap { if case let .browserApprovalRequested(request) = $0 { request } else { nil } }
    }
    var resolved: [String] {
        lock.withLock { all }.compactMap { if case let .browserApprovalResolved(id) = $0 { id } else { nil } }
    }
}

/// Awaits `task` forwarding cancellation to it (see `BrowserApprovalsTests`).
func finish(_ task: Task<Void, any Error>) async throws {
    try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
}

/// An operation's end, polled (never awaited: a hung one must fail a test, not hang it).
final class Outcome: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var error: (any Error)?
    var finished: Bool { lock.withLock { done } }
    var failure: (any Error)? { lock.withLock { error } }
    func run(_ body: @Sendable () async throws -> Void) async {
        var caught: (any Error)?
        do { try await body() } catch { caught = error }
        lock.withLock { done = true; error = caught }
    }
}

/// The agent gate (#321) in `BrowserService`: navigate/history/cdp/open suspend until the person answers, the lane stays
/// free while waiting, grants are per project, cleanup follows the session and project.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceApprovalTests {
    typealias Rig = BrowserServiceTests.Rig

    struct Gate {
        let rig: Rig
        let grants: BrowserGrantStore
        let approvals: BrowserApprovals
        let clock: ManualClock
        let published: ApprovalPublished

        var project: String { rig.temp.url.path }
        var requested: [BrowserApprovalRequest] { published.requested }
    }

    private func withGate(url: String = "https://a.test/", _ body: (Gate) async throws -> Void) async throws {
        let rig = try await Rig.make(url: url)
        let grants = BrowserGrantStore(url: rig.temp.url.appending(path: "browser-grants.json"))
        let clock = ManualClock()
        let published = ApprovalPublished()
        let approvals = BrowserApprovals(
            store: grants, publish: { published.record($0) }, notify: { _ in }, discoveredLoopback: { _ in [] }, clock: clock
        )
        await rig.service.setApprovals(approvals, grants: grants)
        do {
            try await body(Gate(rig: rig, grants: grants, approvals: approvals, clock: clock, published: published))
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    private func code(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do {
            try await body()
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            return nil
        }
    }

    private func waitRequested(_ gate: Gate, _ count: Int = 1) async -> Bool {
        await gate.rig.until { gate.requested.count >= count }
    }

    /// A second project with its own session and tab on `url`.
    private func secondProject(_ rig: Rig, url: String = "https://a.test/") async throws -> (project: Project, tab: BrowserTabID) {
        let path = rig.temp.url.appending(path: "other", directoryHint: .isDirectory).path
        let project = Project(id: ProjectID(host: BrowserServiceTests.host, local: "q"), name: "q", path: path, isGitRepository: false)
        _ = try await rig.store.addProject(at: path) { project }
        let session = Session(
            id: SessionID(host: BrowserServiceTests.host, local: "s2"), projectID: project.id, name: "s2", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1)
        )
        try await rig.store.insert(session)
        let tab = try await rig.store.openBrowserTab(
            url: url, region: .side, in: session.id, newID: BrowserTabID(host: BrowserServiceTests.host, local: "b2"))
        return (project, tab)
    }

    // MARK: Navigate

    @Test func anAgentNavigateToAnUngrantedSiteSuspendsThenProceedsOnAllow() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let task = Task { try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/x"), origin: .agent) }
            #expect(await waitRequested(gate))
            let request = try #require(gate.requested.first)
            #expect(request.site == "b.test" && request.project == gate.project && request.sessionID == rig.session.id)
            #expect(request.tabID == rig.tab && request.url == "https://b.test/x")
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).isEmpty && rig.fake.requests(op: BrowserHostOp.nav).isEmpty, "nothing sent while waiting")
            try await rig.service.answerApproval(BrowserSitesAnswerParams(requestID: request.id, answer: .allow))
            try await finish(task)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["url"] == "https://b.test/x")
            #expect(await rig.service.listGrants(project: gate.project).grants == [BrowserSiteGrant(site: "b.test", decision: .allow)])
        }
    }

    @Test func aDeniedNavigateFailsSiteDeniedWithoutAHostCall() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let task = Task { try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/"), origin: .agent) }
            #expect(await waitRequested(gate))
            try await rig.service.answerApproval(BrowserSitesAnswerParams(requestID: try #require(gate.requested.first).id, answer: .deny))
            #expect(await code { try await finish(task) } == .siteDenied)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).isEmpty && rig.fake.requests(op: BrowserHostOp.nav).isEmpty)
            // The denial is remembered: the next attempt fails at once, no new prompt.
            #expect(await code { try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/y"), origin: .agent) } == .siteDenied)
            #expect(gate.requested.count == 1)
        }
    }

    @Test func aPersonNavigateNeverPrompts() async throws {
        try await withGate { gate in
            let rig = gate.rig
            try await rig.service.navigate(BrowserNavigateParams(tabID: rig.tab, url: "https://b.test/"), origin: .person)
            try await rig.service.reload(rig.target, origin: .person)
            try await rig.service.back(rig.target, origin: .person)
            #expect(gate.requested.isEmpty)
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1)
        }
    }

    @Test func historyOpsOfTheAgentGateOnTheTabsCurrentSite() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let task = Task { try await rig.service.back(rig.target, origin: .agent) }
            #expect(await waitRequested(gate))
            #expect(gate.requested.first?.site == "a.test" && gate.requested.first?.tabID == rig.tab)
            #expect(rig.fake.requests(op: BrowserHostOp.back).isEmpty)
            try await rig.service.answerApproval(BrowserSitesAnswerParams(requestID: try #require(gate.requested.first).id, answer: .allow))
            try await finish(task)
            // Granted: forward and reload go straight through.
            try await rig.service.forward(rig.target, origin: .agent)
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(gate.requested.count == 1)
            #expect(rig.fake.requests(op: BrowserHostOp.forward).count == 1 && rig.fake.requests(op: BrowserHostOp.reload).count == 1)
        }
    }

    @Test func aBlankTabWithoutATargetSkipsTheGate() async throws {
        try await withGate(url: "") { gate in
            try await gate.rig.service.reload(gate.rig.target, origin: .agent)
            #expect(gate.requested.isEmpty)
        }
    }

    // MARK: cdp

    @Test func anAgentCdpAfterARedirectPromptsAndKeepsTheLaneFree() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let second = try await rig.store.openBrowserTab(
                url: "https://a.test/second", region: .side, in: rig.session.id, newID: BrowserTabID(host: BrowserServiceTests.host, local: "c"))
            #expect(second != rig.tab)
            await gate.grants.set(project: gate.project, site: "a.test", .allow)
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            // The page redirected to another site since the grant was given.
            try await rig.store.updateBrowserTab(BrowserTabs.Update(tabID: rig.tab, url: "https://other.test/", title: nil))
            let first = Outcome()
            Task { await first.run { _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics")) } }
            #expect(await waitRequested(gate))
            #expect(gate.requested.first?.site == "other.test")
            #expect(await rig.service.cdpLaneCount == 0, "the wait holds no lane")
            // Another tab's call is not blocked behind the waiting one.
            let other = Outcome()
            Task { await other.run { _ = try await rig.service.cdp(BrowserCdpParams(tabID: second, method: "Page.getLayoutMetrics")) } }
            #expect(await rig.until { other.finished })
            #expect(other.failure == nil && !first.finished)
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).count == 1)
            try await rig.service.answerApproval(BrowserSitesAnswerParams(requestID: try #require(gate.requested.first).id, answer: .allow))
            #expect(await rig.until { first.finished })
            #expect(first.failure == nil && rig.fake.requests(op: BrowserHostOp.cdp).count == 2)
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).last?.args["site"] == "https://other.test/", "the site the person approved")
        }
    }

    /// #537: the host re-checks the committed page against the URL the gate authorized, at dispatch.
    @Test func anAgentCdpTellsTheHostTheSiteItAuthorized() async throws {
        try await withGate(url: "https://a.test/page?q=1") { gate in
            let rig = gate.rig
            await gate.grants.set(project: gate.project, site: "a.test", .allow)
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"error":{"code":-32000,"message":"page not on the authorized site"}}"#])
            let result = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics"))
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).first?.args["site"] == "https://a.test/page?q=1")
            #expect(result.error == BrowserCdpError(code: -32000, message: "page not on the authorized site"), "the host's refusal is the answer")
        }
    }

    @Test func anAgentCdpOnABlankTabAsksTheHostForABlankPage() async throws {
        try await withGate(url: "") { gate in
            let rig = gate.rig
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics"))
            #expect(gate.requested.isEmpty)
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).first?.args["site"] == "")
        }
    }

    /// Call A holds the tab's lane (host reply withheld), call B queues behind it; optionally the page moves to
    /// `redirectTo` before A ends. Returns B's outcome once A has been answered.
    private func queuedBehindALane(_ gate: Gate, redirectTo: String?) async throws -> Outcome {
        let rig = gate.rig
        await gate.grants.set(project: gate.project, site: "a.test", .allow)
        rig.fake.hang(BrowserHostOp.cdp)
        let first = Outcome()
        Task { await first.run { _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics")) } }
        #expect(await rig.until { rig.fake.requests(op: BrowserHostOp.cdp).count == 1 })
        let second = Outcome()
        Task { await second.run { _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics")) } }
        #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 1 })
        if let redirectTo { try await rig.store.updateBrowserTab(BrowserTabs.Update(tabID: rig.tab, url: redirectTo, title: nil)) }
        rig.fake.unhang(BrowserHostOp.cdp)
        rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
        rig.answer(BrowserHostOp.cdp, ok: true)
        #expect(await rig.until { first.finished })
        return second
    }

    @Test func aQueuedCdpCallPromptsForASiteTheTabMovedToBeforeItRuns() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let second = try await queuedBehindALane(gate, redirectTo: "https://bank.test/")
            #expect(await waitRequested(gate))
            #expect(gate.requested.first?.site == "bank.test")
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).count == 1, "nothing sent for the queued call while the prompt is open")
            #expect(await rig.service.cdpLaneCount == 0, "the wait holds no lane")
            #expect(!second.finished)
            try await rig.service.answerApproval(BrowserSitesAnswerParams(requestID: try #require(gate.requested.first).id, answer: .allow))
            #expect(await rig.until { second.finished })
            #expect(second.failure == nil && rig.fake.requests(op: BrowserHostOp.cdp).count == 2)
        }
    }

    @Test func aQueuedCdpCallIsDeniedWithoutAHostCallWhenTheTabMovedToABlockedSite() async throws {
        try await withGate { gate in
            let rig = gate.rig
            await gate.grants.set(project: gate.project, site: "bank.test", .deny)
            let second = try await queuedBehindALane(gate, redirectTo: "https://bank.test/")
            #expect(await rig.until { second.finished })
            #expect((second.failure as? ProtocolError)?.code == .siteDenied)
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).count == 1)
            #expect(gate.requested.isEmpty)
            #expect(await rig.until { await rig.service.cdpLaneCount == 0 })
        }
    }

    @Test func aQueuedCdpCallOnAnUnchangedSiteAsksNothingExtra() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let second = try await queuedBehindALane(gate, redirectTo: nil)
            #expect(await rig.until { second.finished })
            #expect(second.failure == nil && rig.fake.requests(op: BrowserHostOp.cdp).count == 2)
            #expect(gate.requested.isEmpty)
        }
    }

    // MARK: Projects, grants

    @Test func aGrantOfOneProjectDoesNotApplyToAnother() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let other = try await secondProject(rig)
            await gate.grants.set(project: gate.project, site: "a.test", .allow)
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(gate.requested.isEmpty, "project A is granted")
            let task = Task { try await rig.service.reload(BrowserTabTarget(tabID: other.tab), origin: .agent) }
            #expect(await waitRequested(gate))
            #expect(gate.requested.first?.project == other.project.path)
            #expect(gate.requested.first?.firstGrant == true)
            task.cancel()
            _ = await task.result
        }
    }

    @Test func revokingAGrantMakesTheNextAgentOpPromptAgain() async throws {
        try await withGate { gate in
            let rig = gate.rig
            await gate.grants.set(project: gate.project, site: "a.test", .allow)
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(gate.requested.isEmpty)
            await rig.service.revokeGrant(project: gate.project, site: "a.test")
            #expect(await rig.service.listGrants(project: gate.project).grants.isEmpty)
            let task = Task { try await rig.service.reload(rig.target, origin: .agent) }
            #expect(await waitRequested(gate))
            task.cancel()
            _ = await task.result
        }
    }

    @Test func removingAProjectDropsItsGrantsAndPendingPrompts() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let other = try await secondProject(rig)
            await gate.grants.set(project: other.project.path, site: "old.test", .allow)
            let target = BrowserTabTarget(tabID: other.tab)
            let task = Task { try await rig.service.reload(target, origin: .agent) }
            #expect(await waitRequested(gate))
            try await rig.store.removeProject(other.project.id)
            #expect(await code { try await finish(task) } == .approvalRequired)
            #expect(await rig.until { await gate.approvals.pendingCount == 0 })
            #expect(await rig.until { await gate.grants.grants(project: other.project.path).isEmpty })
            #expect(gate.published.resolved == gate.requested.map(\.id))
        }
    }

    @Test func archivingASessionResumesItsWaitersWithAnError() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let task = Task { try await rig.service.reload(rig.target, origin: .agent) }
            #expect(await waitRequested(gate))
            try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            #expect(await code { try await finish(task) } == .approvalRequired)
            #expect(await rig.until { await gate.approvals.pendingCount == 0 })
            #expect(gate.published.resolved == gate.requested.map(\.id))
        }
    }

    @Test func withNoApproverThePromptTimesOutAsApprovalRequired() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let task = Task { try await rig.service.reload(rig.target, origin: .agent) }
            await gate.clock.waitForSleepers(1)
            gate.clock.advance(by: BrowserApprovals.defaultTimeout)
            #expect(await code { try await finish(task) } == .approvalRequired)
            #expect(rig.fake.requests(op: BrowserHostOp.reload).isEmpty)
        }
    }

    // MARK: Without the machinery

    @Test func aServiceWithoutApprovalsLetsAgentOpsThrough() async throws {
        let rig = try await Rig.make()
        try await rig.service.reload(rig.target, origin: .agent)
        #expect(rig.fake.requests(op: BrowserHostOp.reload).count == 1)
        await rig.teardown()
    }

    // MARK: browser.open by the agent

    @Test func anAgentOpeningAURLIsGatedOnThatSite() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let task = Task { try await rig.service.authorizeAgentOpen(session: rig.session.id, url: "https://c.test/") }
            #expect(await waitRequested(gate))
            #expect(gate.requested.first?.site == "c.test" && gate.requested.first?.tabID == nil)
            try await rig.service.answerApproval(BrowserSitesAnswerParams(requestID: try #require(gate.requested.first).id, answer: .allow))
            try await finish(task)
            try await rig.service.authorizeAgentOpen(session: rig.session.id, url: "")
            #expect(gate.requested.count == 1)
        }
    }

    // MARK: Local files (ADR 0022)

    @Test func anAgentOpeningALocalFileNeverPrompts() async throws {
        try await withGate { gate in
            try await gate.rig.service.authorizeAgentOpen(session: gate.rig.session.id, url: "file:///tmp/mock/index.html")
            #expect(gate.requested.isEmpty)
        }
    }

    @Test func agentOpsOnALocalFilePageNeverPromptAndCdpNamesTheFilePageToTheHost() async throws {
        try await withGate(url: "file:///tmp/mock/index.html") { gate in
            let rig = gate.rig
            try await rig.service.reload(rig.target, origin: .agent)
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics"))
            #expect(gate.requested.isEmpty)
            #expect(rig.fake.requests(op: BrowserHostOp.reload).count == 1)
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).first?.args["site"] == "file:///tmp/mock/index.html")
        }
    }

    @Test func everyLocalFilePageSharesOneOriginAndAWebPageIsAnother() {
        #expect(BrowserService.origin(of: "file:///tmp/a/index.html") == BrowserService.origin(of: "file:///Users/x/b.html"))
        #expect(BrowserService.origin(of: "file:///tmp/a/index.html") != BrowserService.origin(of: "https://a.test/"))
    }

    // MARK: Allow once, revoke, bad sessions

    @Test func allowOnceCoversTheSessionsNextOpsButAnotherSessionOfTheProjectPrompts() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let first = Task { try await rig.service.reload(rig.target, origin: .agent) }
            #expect(await waitRequested(gate))
            try await rig.service.answerApproval(BrowserSitesAnswerParams(requestID: try #require(gate.requested.first).id, answer: .allowOnce))
            try await finish(first)
            try await rig.service.forward(rig.target, origin: .agent)
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(gate.requested.count == 1)
            #expect(await rig.service.listGrants(project: gate.project).grants.isEmpty, "never persisted")
            // Another session of the same project is not covered.
            let session = Session(
                id: SessionID(host: BrowserServiceTests.host, local: "s3"), projectID: rig.session.projectID, name: "s3", workspace: .root,
                status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1))
            try await rig.store.insert(session)
            let tab = try await rig.store.openBrowserTab(
                url: "https://a.test/", region: .side, in: session.id, newID: BrowserTabID(host: BrowserServiceTests.host, local: "b3"))
            let other = Task { try await rig.service.reload(BrowserTabTarget(tabID: tab), origin: .agent) }
            #expect(await waitRequested(gate, 2))
            #expect(gate.requested.last?.sessionID == session.id)
            other.cancel()
            _ = await other.result
        }
    }

    @Test func revokingASiteAlsoEndsAllowOnceForIt() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let first = Task { try await rig.service.reload(rig.target, origin: .agent) }
            #expect(await waitRequested(gate))
            try await rig.service.answerApproval(BrowserSitesAnswerParams(requestID: try #require(gate.requested.first).id, answer: .allowOnce))
            try await finish(first)
            try await rig.service.reload(rig.target, origin: .agent)
            #expect(gate.requested.count == 1)
            await rig.service.revokeGrant(project: gate.project, site: "a.test")
            let again = Task { try await rig.service.reload(rig.target, origin: .agent) }
            #expect(await waitRequested(gate, 2))
            again.cancel()
            _ = await again.result
        }
    }

    @Test func anAgentOpenForAMissingOrArchivedSessionFailsWithoutAPrompt() async throws {
        try await withGate { gate in
            let rig = gate.rig
            let missing = SessionID(host: BrowserServiceTests.host, local: "nope")
            #expect(await code { try await rig.service.authorizeAgentOpen(session: missing, url: "https://c.test/") } == .notFound)
            try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            #expect(await code { try await rig.service.authorizeAgentOpen(session: rig.session.id, url: "https://c.test/") } == .notFound)
            #expect(gate.requested.isEmpty && gate.published.resolved.isEmpty)
        }
    }
}
