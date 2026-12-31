import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Browser requests from a local client the enforcing person gate doesn't know as the person (ADR 0007, #520): its
/// navigation, input, video and viewer requests act with agent origin (never asked about since #1240), the inspector and
/// native answers are refused; the person and remote callers are unaffected.
@Suite(.timeLimit(.minutes(1))) struct BrowserUnverifiedCallerTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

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

    private func code(_ response: Response) -> ProtocolError.Code? {
        if case .failure(let error) = response { return error.code }
        return nil
    }

    static let move = ["type": "mouse", "phase": "move", "x": "1", "y": "1"]
    static let click = ["type": "mouse", "phase": "down", "x": "1", "y": "1"]

    /// #1240: no prompt in front of any of them, private addresses included.
    @Test func navigationOpenAndViewingGoStraightThrough() async throws {
        try await withRig { rig in
            guard case .browserTab = await rig.unverified(.browserOpen(BrowserOpenParams(sessionID: rig.session.id, url: "http://localhost:4778/"))) else {
                Issue.record("open refused"); return
            }
            #expect(await rig.unverified(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "http://192.168.1.5/"))) == .accepted)
            #expect(await rig.unverified(.browserReload(rig.target)) == .accepted)
            #expect(await rig.unverified(.browserViewerAttach(BrowserViewerAttachParams(tabID: rig.tab, attached: true))) == .accepted)
            #expect(await rig.service.isViewed(rig.tab))
            #expect(await rig.handler.pendingNotices(scope: nil).isEmpty)
        }
    }

    @Test func itDrivesThePageAsTheAgentAndThePersonTakesItOver() async throws {
        try await withRig { rig in
            let connection = UUID()
            #expect(await rig.unverified(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://a.test/x")), connection: connection) == .accepted)
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.agentActive == true, "agent origin")
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, args: Self.click))) == .accepted)
            #expect(code(await rig.unverified(.browserInput(BrowserInputParams(tabID: rig.tab, args: Self.move)), connection: connection)) == .browserTaken)
        }
    }

    /// #1707: a click in Percolator's section counts only for an input the daemon named, and only the person's is.
    @Test func onlyThePersonsInputIsNamedForTheIssueSection() async throws {
        try await withRig { rig in
            #expect(await rig.person(.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: BrowserServiceIssueSectionTests.page))) == .accepted)
            rig.fake.emit(BrowserHostEvent(event: BrowserHostEventName.url, tab: rig.tab.local, data: ["url": BrowserServiceIssueSectionTests.page]))
            #expect(await rig.until { if !rig.fake.requests(op: BrowserHostOp.section).isEmpty { await rig.service.sectionsAreIdle } else { false } })
            let input = Request.browserInput(BrowserInputParams(tabID: rig.tab, args: Self.click))
            #expect(await rig.person(input) == .accepted)
            #expect(await rig.unverified(input) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.input).map { $0.args["by"] != nil } == [true, false])
            #expect(await rig.person(.browserInput(BrowserInputParams(tabID: rig.tab, remote: .text("a")))) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.remoteInput).last?.args["by"] != nil)
        }
    }

    @Test func theInspectorAndNativeAnswersAreThePersons() async throws {
        try await withRig { rig in
            let remoteMove = BrowserRemoteInput.mouse(.init(type: .move, button: .none, x: 0.5, y: 0.5, clicks: 0, modifiers: 0))
            let refused: [Request] = [
                .browserInspectorOpen(rig.target),
                .browserControl(rig.target),
                .browserInspectorClose(rig.target),
                .browserNativeAnswer(BrowserNativeAnswerParams(tabID: rig.tab, id: 1, answer: .paths(["/etc/passwd"]))),
                .browserInput(BrowserInputParams(tabID: rig.tab, args: Self.move, surface: .inspector)),
                .browserInput(BrowserInputParams(tabID: rig.tab, remote: remoteMove, surface: .inspector)),
                .browserMediaAttach(BrowserMediaAttachParams(tabID: rig.tab, maxPixels: 1_000_000, maxFps: 30, codecs: [.h264], surface: .inspector)),
                .browserViewerAttach(BrowserViewerAttachParams(tabID: rig.tab, attached: true, surface: .inspector))
            ] + ToolScopeRoutingTests.browserNotesSamples(rig.tab)
            for request in refused {
                #expect(code(await rig.unverified(request)) == .personRequired, "\(request.method)")
            }
            #expect(rig.fake.requests.isEmpty)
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

    @Test func thePersonAndRemoteCallersActAsThePerson() async throws {
        try await withRig { rig in
            let navigate = Request.browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: "https://new.test/"))
            #expect(await rig.person(navigate) == .accepted)
            #expect(await rig.handler.handle(.browserReload(rig.target), connection: UUID(), isRemote: true) == .accepted)
            #expect(await rig.handler.handle(navigate, connection: UUID(), isRemote: false, scope: nil, unverified: false) == .accepted)
            #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.first?.agentActive != true)
        }
    }
}
