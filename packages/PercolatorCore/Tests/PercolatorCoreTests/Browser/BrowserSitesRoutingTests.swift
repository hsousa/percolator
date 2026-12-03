import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Hello-time replay of pending notices: a handler stub answers hello and a fixed catch-up list.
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

/// `browserSites.*` routing (#321; only clear is live since #1240) and agent ops that never ask.
@Suite(.timeLimit(.minutes(1))) struct BrowserSitesRoutingTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

    static let sessionID = SessionID(host: HostID(rawValue: "t"), local: "s")

    static func request(_ id: String, site: String = "b.test") -> BrowserApprovalRequest {
        BrowserApprovalRequest(id: id, sessionID: sessionID, tabID: nil, project: "/p", site: site, url: nil, firstGrant: false)
    }

    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        do {
            try await body(rig)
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
        try await withRig { rig in
            let requests: [Request] = [
                .browserSitesList(BrowserSitesProject(project: "/p")),
                .browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "keep.test")),
                .browserSitesAnswer(BrowserSitesAnswerParams(requestID: "x", answer: .allow)),
                .browserSitesClear(BrowserSitesClearParams(project: "/p", site: "keep.test"))
            ]
            for request in requests { #expect(isFailure(await rig.scoped(request), .invalidRequest), "\(request.method)") }
            #expect(rig.fake.requests(op: BrowserHostOp.siteClear).isEmpty)
            #expect(RequestHandler.personOnly(requests[0]).message == "browserSites.list is for the person")
        }
    }

    /// #1240: a 26.1 client's list/revoke/answer read as nothing saved or pending, locally and remotely.
    @Test(arguments: [false, true]) func anOlderClientsListRevokeAndAnswerAreNoOps(isRemote: Bool) async throws {
        try await withRig { rig in
            let handle = { (request: Request) in await rig.handler.handle(request, connection: UUID(), isRemote: isRemote) }
            #expect(await handle(.browserSitesList(BrowserSitesProject(project: "/p"))) == .browserSiteGrants(BrowserSiteGrantList(grants: [], persisted: true)))
            #expect(await handle(.browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "a.test"))) == .accepted)
            #expect(isFailure(await handle(.browserSitesAnswer(BrowserSitesAnswerParams(requestID: "r1", answer: .allow))), .notFound))
            #expect(rig.fake.requests.isEmpty, "no host traffic")
        }
    }

    @Test func aPersonClearsASiteAndANonCanonicalSiteIsRefused() async throws {
        try await withRig { rig in
            #expect(await rig.person(.browserSitesClear(BrowserSitesClearParams(project: "/p", site: "a.test"))) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.siteClear).map(\.args) == [["site": "a.test"]])
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).isEmpty)
            let before = rig.fake.requests.count
            #expect(isFailure(await rig.person(.browserSitesClear(BrowserSitesClearParams(project: "/p", site: "www.a.test"))), .invalidRequest))
            #expect(rig.fake.requests.count == before)
        }
    }

    /// #1240: a tool opens and navigates to private and public sites at once, and its cdp names no site to the host (the
    /// host's own private-network rules still hold, ADR 0024).
    @Test func aToolsOpenNavigateBackAndCdpGoStraightThrough() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            for url in ["http://localhost:4778/", "http://192.168.1.5/", "https://new.test/"] {
                guard case .browserTab = await rig.scoped(.browserOpen(BrowserOpenParams(sessionID: rig.session.id, url: url))) else {
                    Issue.record("\(url) wasn't opened"); continue
                }
            }
            #expect(await rig.scoped(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "http://10.0.0.2:8080/"))) == .accepted)
            #expect(await rig.scoped(.browserBack(rig.target)) == .accepted)
            guard case .browserCdp = await rig.scoped(.browserCdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics"))) else {
                Issue.record("cdp refused"); return
            }
            let cdp = try #require(rig.fake.requests(op: BrowserHostOp.cdp).first)
            #expect(cdp.args["site"] == nil)
            #expect(await rig.handler.pendingNotices(scope: nil).isEmpty)
        }
    }

    // MARK: Hello replay

    @Test func aNewConnectionIsReplayedThePendingPromptsAndOthersAreNot() async throws {
        let replay = ReplayHandler()
        let f = try await RemoteFixture(serverHandler: replay)
        await replay.set(store: f.store)
        let existing = Peer({ let (client, served) = LoopbackTransport.pair(); f.server.adopt(served); return client }())
        try await existing.hello()
        let pending = Self.request("r1")
        await replay.setPending([.browserApprovalRequested(pending)])
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = Peer({ let (client, served) = LoopbackTransport.pair(); f.server.adopt(served); return client }())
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
