import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Browser requests from a local client the enforcing person gate doesn't know as the person (ADR 0007, #520): its
/// navigation, input, video and viewer requests act with agent origin (site-gated), the inspector and native answers are
/// refused; the person and remote callers are unaffected.
@Suite(.timeLimit(.minutes(1))) struct BrowserUnverifiedCallerTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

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

    private func code(_ response: Response) -> ProtocolError.Code? {
        if case .failure(let error) = response { return error.code }
        return nil
    }

    static let move = ["type": "mouse", "phase": "move", "x": "1", "y": "1"]
    static let remoteMove = BrowserRemoteInput.mouse(.init(type: .move, button: .none, x: 0.5, y: 0.5, clicks: 0, modifiers: 0))

    @Test func navigationInputVideoAndViewingWaitForSiteApproval() async throws {
        try await withRig { rig, approvals, grants in
            let requests: [Request] = [
                .browserOpen(BrowserOpenParams(sessionID: rig.session.id, url: "https://new.test/")),
                .browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://new.test/")),
                .browserBack(rig.target),
                .browserForward(rig.target),
                .browserReload(rig.target),
                .browserInput(BrowserInputParams(tabID: rig.tab, args: Self.move)),
                .browserInput(BrowserInputParams(tabID: rig.tab, remote: Self.remoteMove)),
                .browserMediaAttach(BrowserMediaAttachParams(tabID: rig.tab, maxPixels: 1_000_000, maxFps: 30, codecs: [.h264])),
                .browserViewerAttach(BrowserViewerAttachParams(tabID: rig.tab, attached: true))
            ]
            for request in requests {
                let before = rig.fake.requests.count
                let task = Task { await rig.unverified(request) }
                #expect(await rig.until { await approvals.pendingCount == 1 }, "\(request.method) suspends")
                let pending = try #require(await approvals.pendingRequests().first)
                #expect(rig.fake.requests.count == before, "\(request.method): nothing reaches the host while waiting")
                try await approvals.answer(requestID: pending.id, .deny)
                #expect(await untilCancelled(task).map(code) == .some(.siteDenied), "\(request.method)")
                #expect(rig.fake.requests.count == before, "\(request.method): nothing reaches the host when denied")
                await grants.revoke(project: pending.project, site: pending.site)
            }
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.count == 1, "no tab opened")
            #expect(await !rig.service.isViewed(rig.tab), "no viewer attached")
        }
    }

    @Test func anApprovedSiteIsDrivenAsTheAgentAndThePersonTakesItOver() async throws {
        try await withRig { rig, approvals, _ in
            let connection = UUID()
            let navigate = Task { await rig.unverified(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/x")), connection: connection) }
            #expect(await rig.until { await approvals.pendingCount == 1 })
            try await approvals.answer(requestID: #require(await approvals.pendingRequests().first).id, .allow)
            #expect(await untilCancelled(navigate) == .accepted)
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.agentActive == true, "agent origin")
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, args: Self.move))) == .accepted)
            #expect(code(await rig.unverified(.browserInput(BrowserInputParams(tabID: rig.tab, args: Self.move)), connection: connection)) == .browserTaken)
            let attach = BrowserViewerAttachParams(tabID: rig.tab, attached: true)
            #expect(await rig.unverified(.browserViewerAttach(attach), connection: connection) == .accepted)
            #expect(await rig.service.isViewed(rig.tab))
            #expect(await approvals.pendingCount == 0)
        }
    }

    /// #547: its prompt names where it runs, its Allow is its connection's alone (never a grant, never the agent's), the
    /// agent's grant never covers it, and its connection's end drops its prompts.
    @Test func itsPromptNamesItAndItsAnswersAreItsConnectionsAlone() async throws {
        try await withRig { rig, approvals, grants in
            await rig.service.setAskerOrigin { _ in #"from "curl" on ttys003, outside Percolator"# }
            let project = try #require(await rig.f.store.project(rig.session.projectID)?.path)
            await grants.set(project: project, site: "granted.test", .allow)
            #expect(await rig.scoped(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://granted.test/"))) == .accepted)
            #expect(await approvals.pendingCount == 0, "the agent's grant")
            let connection = UUID()
            let navigate = BrowserNavigateParams(tabID: rig.tab, url: "https://granted.test/x")
            let first = Task { await rig.unverified(.browserNavigate(navigate), connection: connection) }
            #expect(await rig.until { await approvals.pendingCount == 1 }, "the agent's grant doesn't cover it")
            let prompt = try #require(await approvals.pendingRequests().first)
            #expect(prompt.asker == #"from "curl" on ttys003, outside Percolator"# && prompt.site == "granted.test")
            try await approvals.answer(requestID: prompt.id, .allow)
            #expect(await untilCancelled(first) == .accepted)
            #expect(await rig.unverified(.browserNavigate(navigate), connection: connection) == .accepted, "its own Allow")
            #expect(await grants.grants(project: project) == [BrowserSiteGrant(site: "granted.test", decision: .allow)], "no grant written")
            // Another connection asks for itself; its closing resolves its prompt (before the server drains its requests).
            let other = UUID()
            let second = Task { await rig.unverified(.browserNavigate(navigate), connection: other) }
            #expect(await rig.until { await approvals.pendingCount == 1 })
            await rig.handler.connectionClosing(other)
            #expect(await untilCancelled(second).map(code) == .some(.approvalRequired))
            #expect(await approvals.pendingCount == 0)
            // The first connection's end forgets its Allow (a reused id would ask again).
            await rig.handler.connectionClosing(connection)
            await rig.handler.connectionEnded(connection)
            let third = Task { await rig.unverified(.browserNavigate(navigate), connection: connection) }
            #expect(await rig.until { await approvals.pendingCount == 1 })
            try await approvals.answer(requestID: #require(await approvals.pendingRequests().first).id, .deny)
            #expect(await untilCancelled(third).map(code) == .some(.siteDenied))
            #expect(await grants.grants(project: project) == [BrowserSiteGrant(site: "granted.test", decision: .allow)], "no deny written")
        }
    }

    @Test func detachingNeedsNoApproval() async throws {
        try await withRig { rig, approvals, _ in
            let detach = BrowserViewerAttachParams(tabID: rig.tab, attached: false)
            #expect(await rig.unverified(.browserViewerAttach(detach)) == .accepted)
            #expect(await approvals.pendingCount == 0)
        }
    }

    @Test func theInspectorAndNativeAnswersAreThePersons() async throws {
        try await withRig { rig, approvals, grants in
            let project = try #require(await rig.f.store.project(rig.session.projectID)?.path)
            await grants.set(project: project, site: "a.test", .allow)
            let refused: [Request] = [
                .browserInspectorOpen(rig.target),
                .browserControl(rig.target),
                .browserInspectorClose(rig.target),
                .browserNativeAnswer(BrowserNativeAnswerParams(tabID: rig.tab, id: 1, answer: .paths(["/etc/passwd"]))),
                .browserInput(BrowserInputParams(tabID: rig.tab, args: Self.move, surface: .inspector)),
                .browserInput(BrowserInputParams(tabID: rig.tab, remote: Self.remoteMove, surface: .inspector)),
                .browserMediaAttach(BrowserMediaAttachParams(tabID: rig.tab, maxPixels: 1_000_000, maxFps: 30, codecs: [.h264], surface: .inspector)),
                .browserViewerAttach(BrowserViewerAttachParams(tabID: rig.tab, attached: true, surface: .inspector))
            ]
            for request in refused {
                #expect(code(await rig.unverified(request)) == .personRequired, "\(request.method)")
            }
            #expect(rig.fake.requests.isEmpty)
            #expect(await approvals.pendingCount == 0)
        }
    }

    /// A handler that doesn't read `unverified` (the protocol default) refuses such a caller every browser request: it
    /// can't tell it from the person (fails closed, like an unknown scope). Other requests go through.
    @Test func theDefaultHandlerRefusesUnverifiedBrowserRequests() async {
        struct Plain: RequestHandling {
            func handle(_ request: Request) async -> Response { .accepted }
        }
        let tab = BrowserTabID(host: HostID(rawValue: "t"), local: "b")
        let reload = Request.browserReload(BrowserTabTarget(tabID: tab))
        #expect(code(await Plain().handle(reload, connection: UUID(), isRemote: false, scope: nil, unverified: true)) == .personRequired)
        #expect(await Plain().handle(reload, connection: UUID(), isRemote: false, scope: nil, unverified: false) == .accepted)
        #expect(await Plain().handle(.accountList, connection: UUID(), isRemote: false, scope: nil, unverified: true) == .accepted)
    }

    @Test func thePersonAndRemoteCallersAreNotGated() async throws {
        try await withRig { rig, approvals, _ in
            let navigate = Request.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://new.test/"))
            #expect(await rig.person(navigate) == .accepted)
            #expect(await rig.handler.handle(.browserReload(rig.target), connection: UUID(), isRemote: true) == .accepted)
            #expect(await rig.handler.handle(navigate, connection: UUID(), isRemote: false, scope: nil, unverified: false) == .accepted)
            #expect(await approvals.pendingCount == 0)
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.agentActive != true)
        }
    }
}
