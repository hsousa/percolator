import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Hello-time replay of pending approvals: a handler stub answers hello and a fixed catch-up list.
private actor ReplayHandler: RequestHandling {
    private var store: StateStore?
    private var pending: [Event] = []
    func set(store: StateStore) { self.store = store }
    func setPending(_ events: [Event]) { pending = events }

    func handle(_ request: Request) async -> Response {
        guard case .hello = request, let store else { return .accepted }
        let state = await store.welcomeState()
        return .welcome(Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"),
            snapshot: state.snapshot, seq: state.seq, epoch: state.epoch
        ))
    }

    func pendingNotices(scope: ToolScope?) async -> [Event] { scope == nil ? pending : [] }
    func connectionEnded(_ connection: UUID) {}
}

/// `browserSites.*` routing and the approval events' reach (#321).
@Suite(.timeLimit(.minutes(1))) struct BrowserApprovalRoutingTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

    static let sessionID = SessionID(host: HostID(rawValue: "t"), local: "s")

    static func request(_ id: String, site: String = "b.test") -> BrowserApprovalRequest {
        BrowserApprovalRequest(id: id, sessionID: sessionID, tabID: nil, project: "/p", site: site, url: nil, firstGrant: false)
    }

    private func withRig(_ body: (Rig, BrowserApprovals, BrowserGrantStore) async throws -> Void) async throws {
        let rig = try await Rig.make()
        let grants = BrowserGrantStore(url: rig.f.temp.url.appending(path: "browser-grants.json"))
        let approvals = BrowserApprovals(
            store: grants, publish: { _ in }, notify: { _ in }, discoveredLoopback: { _ in [] }, clock: ManualClock()
        )
        await rig.service.setApprovals(approvals, grants: grants)
        do {
            try await body(rig, approvals, grants)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    private func isFailure(_ response: Response, _ code: ProtocolError.Code) -> Bool {
        if case let .failure(error) = response { return error.code == code }
        return false
    }

    @Test func aToolScopeIsRefusedEveryBrowserSitesRequest() async throws {
        try await withRig { rig, _, grants in
            await grants.set(project: "/p", site: "keep.test", .allow)
            let requests: [Request] = [
                .browserSitesList(BrowserSitesProject(project: "/p")),
                .browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "keep.test")),
                .browserSitesAnswer(BrowserSitesAnswerParams(requestID: "x", answer: .allow)),
                .browserSitesClear(BrowserSitesClearParams(project: "/p", site: "keep.test"))
            ]
            for request in requests { #expect(isFailure(await rig.scoped(request), .invalidRequest), "\(request.method)") }
            #expect(await grants.grants(project: "/p").count == 1, "nothing revoked")
            #expect(RequestHandler.personOnly(requests[0]).message == "browserSites.list is for the person")
        }
    }

    @Test func aPersonListsRevokesAndAnswers() async throws {
        try await withRig { rig, approvals, grants in
            await grants.set(project: "/p", site: "a.test", .allow)
            #expect(await rig.person(.browserSitesList(BrowserSitesProject(project: "/p"))) == .browserSiteGrants(BrowserSiteGrantList(grants: [BrowserSiteGrant(site: "a.test", decision: .allow)], persisted: true)))
            #expect(await rig.person(.browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "a.test"))) == .accepted)
            #expect(await grants.grants(project: "/p").isEmpty)
            #expect(isFailure(await rig.person(.browserSitesAnswer(BrowserSitesAnswerParams(requestID: "nope", answer: .allow))), .notFound))
            _ = approvals
        }
    }

    @Test func aRemoteConnectionMayAnswerAPrompt() async throws {
        try await withRig { rig, approvals, grants in
            let sessionID = rig.session.id
            let task = Task { try await approvals.authorize(session: sessionID, tab: nil, project: "/p", url: "https://b.test/") }
            _ = await rig.until { await approvals.pendingCount == 1 }
            let pending = try #require(await approvals.pendingRequests().first)
            let answer = await rig.handler.handle(
                .browserSitesAnswer(BrowserSitesAnswerParams(requestID: pending.id, answer: .allow)), connection: UUID(), isRemote: true)
            #expect(answer == .accepted)
            try await task.value
            #expect(await grants.decision(project: "/p", site: "b.test") == .allow)
        }
    }

    @Test func aPersonClearsASiteAndANonCanonicalSiteIsRefused() async throws {
        try await withRig { rig, _, grants in
            await grants.set(project: "/p", site: "a.test", .allow)
            #expect(await rig.person(.browserSitesClear(BrowserSitesClearParams(project: "/p", site: "a.test"))) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.siteClear).map(\.args) == [["site": "a.test"]])
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).isEmpty)
            #expect(await grants.decision(project: "/p", site: "a.test") == .allow, "clear keeps the grant")
            let before = rig.fake.requests.count
            #expect(isFailure(await rig.person(.browserSitesClear(BrowserSitesClearParams(project: "/p", site: "www.a.test"))), .invalidRequest))
            #expect(rig.fake.requests.count == before)
        }
    }

    @Test func aToolsBrowserOpenWithAURLIsGated() async throws {
        try await withRig { rig, approvals, _ in
            let open = Request.browserOpen(BrowserOpenParams(sessionID: rig.session.id, url: "https://new.test/"))
            let task = Task { await rig.scoped(open) }
            #expect(await rig.until { await approvals.pendingCount == 1 })
            let before = await rig.f.store.session(rig.session.id)?.browserTabs?.count
            #expect(before == 1, "the tab isn't made while waiting")
            let pending = try #require(await approvals.pendingRequests().first)
            try await approvals.answer(requestID: pending.id, .deny)
            #expect(isFailure(await task.value, .siteDenied))
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.count == 1)
            // The person opens anything.
            guard case .browserTab = await rig.person(open) else { Issue.record("person open refused"); return }
        }
    }

    @Test func aToolsNavigateBackAndCdpOnItsOwnTabAreGated() async throws {
        try await withRig { rig, approvals, grants in
            let requests: [Request] = [
                .browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://new.test/")),
                .browserBack(rig.target),
                .browserCdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics"))
            ]
            for request in requests {
                let task = Task { await rig.scoped(request) }
                #expect(await rig.until { await approvals.pendingCount == 1 }, "\(request.method) suspends")
                let pending = try #require(await approvals.pendingRequests().first)
                #expect(rig.fake.requests(op: BrowserHostOp.cdp).isEmpty && rig.fake.requests(op: BrowserHostOp.back).isEmpty)
                try await approvals.answer(requestID: pending.id, .deny)
                #expect(isFailure(await task.value, .siteDenied), "\(request.method)")
                await grants.revoke(project: pending.project, site: pending.site)
            }
        }
    }

    @Test func pendingNoticesAreThePendingPromptsForANonToolConnectionOnly() async throws {
        try await withRig { rig, approvals, _ in
            let sessionID = rig.session.id
            let task = Task { try await approvals.authorize(session: sessionID, tab: nil, project: "/p", url: "https://b.test/") }
            _ = await rig.until { await approvals.pendingCount == 1 }
            let pending = await approvals.pendingRequests()
            #expect(await rig.handler.pendingNotices(scope: nil) == pending.map { .browserApprovalRequested($0) })
            #expect(await rig.handler.pendingNotices(scope: rig.scope).isEmpty)
            task.cancel()
            _ = await task.result
        }
    }

    // MARK: Reach

    @Test func toolScopesAdmitNoApprovalEventAndTheyStayLocalAndRemoteAlike() {
        let scope = ToolScope(sessionID: Self.sessionID, agentID: AgentID(host: HostID(rawValue: "t"), local: "a"))
        let request = Event.browserApprovalRequested(Self.request("r1"))
        #expect(!scope.admits(request) && !scope.admits(.browserApprovalResolved("r1")))
        #expect(!DaemonServer.isLocalOnly(request) && !DaemonServer.isLocalOnly(.browserApprovalResolved("r1")))
    }

    @Test func aRemoteConnectionReceivesApprovalEvents() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        await f.store.publishNotice(.browserApprovalRequested(Self.request("r1")))
        await f.store.publishNotice(.browserApprovalResolved("r1"))
        #expect(try await remote.event(includingDevices: false) == .browserApprovalRequested(Self.request("r1")))
        #expect(try await remote.event(includingDevices: false) == .browserApprovalResolved("r1"))
        await f.finish()
    }

    @Test func aNewConnectionIsReplayedThePendingPromptsAndOthersAreNot() async throws {
        let replay = ReplayHandler()
        let f = try await RemoteFixture(serverHandler: replay)
        await replay.set(store: f.store)
        let existing = Peer(try { let (client, served) = LoopbackTransport.pair(); f.server.adopt(served); return client }())
        try await existing.hello()
        let pending = Self.request("r1")
        await replay.setPending([.browserApprovalRequested(pending)])
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = Peer(try { let (client, served) = LoopbackTransport.pair(); f.server.adopt(served); return client }())
        try await local.hello()
        #expect(try await remote.event(includingDevices: false) == .browserApprovalRequested(pending), "a remote connection too")
        #expect(try await local.event(includingDevices: false) == .browserApprovalRequested(pending))
        // The connection that was already there only hears what is published later.
        await f.store.publishNotice(.browserApprovalResolved("r1"))
        #expect(try await existing.event(includingDevices: false) == .browserApprovalResolved("r1"))
        #expect(try await local.event(includingDevices: false) == .browserApprovalResolved("r1"))
        await f.finish()
    }
}
