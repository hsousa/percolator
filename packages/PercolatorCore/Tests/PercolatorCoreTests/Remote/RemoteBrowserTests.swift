import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A remote connection's `browser.*` requests (#319) are admitted only under the session topic of the session they name
/// or of the session holding their tab; the gate fails closed.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteBrowserTests {
    static let host = HostID(rawValue: "t")
    static let session = SessionID(host: host, local: "s")
    static let other = SessionID(host: host, local: "other")
    static let tab = BrowserTabID(host: host, local: "tab")
    static let otherTab = BrowserTabID(host: host, local: "other-tab")

    static func requests(session: SessionID, tab: BrowserTabID) -> [Request] {
        [.browserOpen(BrowserOpenParams(sessionID: session, url: "")),
         .browserUpdate(BrowserUpdateParams(tabID: tab, url: "https://a.test/"))]
            + ToolScopeRoutingTests.browserTabSamples(tab)
    }

    /// #344 native UI requests: never for a remote connection (a remote viewer would name files of another machine).
    static func isNativeUI(_ request: Request) -> Bool {
        switch request {
        case .browserViewerAttach, .browserNativeAnswer: true
        default: false
        }
    }

    /// The requests a remote connection may send under the topic (every one but the native UI ones; input in its remote
    /// form, #317).
    static func remoteRequests(session: SessionID, tab: BrowserTabID) -> [Request] {
        requests(session: session, tab: tab).filter { !isNativeUI($0) }.map { request in
            guard case .browserInput(let params) = request else { return request }
            return .browserInput(BrowserInputParams(tabID: params.tabID, remote: .copy))
        }
    }

    func peer(_ f: RemoteFixture) async throws -> Peer {
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key, source: "10.0.0.1")
        try await peer.hello()
        return peer
    }

    private func expectRefused(_ peer: Peer, _ request: Request, code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        guard case .failure(let error) = try await peer.request(request) else {
            Issue.record("\(request.method) passed", sourceLocation: sourceLocation); return
        }
        #expect(error.code == code, "\(request.method): \(error.message)", sourceLocation: sourceLocation)
    }

    private func browserMethods(_ f: RemoteFixture) async -> [String] {
        await f.handler.methods.filter { $0.hasPrefix("browser.") }
    }

    @Test func everyBrowserRequestNeedsItsSessionsTopic() async throws {
        let f = try await RemoteFixture(sessions: FakeSessions(browserTabs: [Self.tab: Self.session, Self.otherTab: Self.other]))
        let peer = try await peer(f)
        let requests = Self.remoteRequests(session: Self.session, tab: Self.tab)
        #expect(requests.count == 13)
        #expect(requests.contains { if case .browserMediaAttach = $0 { true } else { false } })
        #expect(requests.contains { if case .browserMediaDetach = $0 { true } else { false } })
        for request in requests { try await expectRefused(peer, request, code: .notSubscribed) }
        #expect(try await peer.request(.sub(.session(Self.other))) == .accepted)
        for request in requests { try await expectRefused(peer, request, code: .notSubscribed) }
        #expect(await browserMethods(f).isEmpty)
        #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
        for request in requests { #expect(try await peer.request(request) == .accepted, "\(request.method)") }
        #expect(await browserMethods(f).count == 13)
        await f.finish()
    }

    /// #317: a remote viewer sends `remote` input only: `args` (the host's raw `input`), both, or neither are refused under
    /// the topic too, before any handler.
    @Test func remoteConnectionsSendRemoteInputOnly() async throws {
        let f = try await RemoteFixture(sessions: FakeSessions(browserTabs: [Self.tab: Self.session]))
        let peer = try await peer(f)
        #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
        let raw = ["type": "mouse", "phase": "move", "x": "1", "y": "1"]
        for params in [BrowserInputParams(tabID: Self.tab, args: raw), BrowserInputParams(tabID: Self.tab, args: raw, remote: .copy),
                       BrowserInputParams(tabID: Self.tab)] {
            guard case .failure(let error) = try await peer.request(.browserInput(params)) else {
                Issue.record("accepted"); continue
            }
            #expect(error.code == .invalidRequest && error.message.contains("Remote viewers send remote input"))
        }
        #expect(await browserMethods(f).isEmpty)
        #expect(try await peer.request(.browserInput(BrowserInputParams(tabID: Self.tab, remote: .text("a")))) == .accepted)
        #expect(await browserMethods(f) == ["browser.input"])
        await f.finish()
    }

    /// Native UI requests (#344) from a remote peer are refused even under the session topic and never reach the handler
    /// (an answer naming `paths` would hand the host files of this Mac on a remote peer's word).
    @Test func nativeUIRequestsAreRefusedForARemoteConnection() async throws {
        let f = try await RemoteFixture(sessions: FakeSessions(browserTabs: [Self.tab: Self.session]))
        let peer = try await peer(f)
        let native = Self.requests(session: Self.session, tab: Self.tab).filter(Self.isNativeUI)
            + [.browserNativeAnswer(BrowserNativeAnswerParams(tabID: Self.tab, id: 1, answer: .paths(["/etc/passwd"]))),
               .browserNativeAnswer(BrowserNativeAnswerParams(tabID: Self.tab, id: 1, answer: .allow(true))),
               .browserViewerAttach(BrowserViewerAttachParams(tabID: Self.tab, attached: false))]
        #expect(native.count == 5)
        for request in native { try await expectRefused(peer, request, code: .invalidRequest) }
        #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
        for request in native { try await expectRefused(peer, request, code: .invalidRequest) }
        #expect(await browserMethods(f).isEmpty)
        await f.finish()
    }

    /// Joined to one session: another session's tab is still refused, under that session's name.
    @Test func anotherSessionsTabIsRefused() async throws {
        let f = try await RemoteFixture(sessions: FakeSessions(browserTabs: [Self.tab: Self.session, Self.otherTab: Self.other]))
        let peer = try await peer(f)
        #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
        for request in Self.remoteRequests(session: Self.other, tab: Self.otherTab) {
            try await expectRefused(peer, request, code: .notSubscribed)
        }
        #expect(await browserMethods(f).isEmpty)
        await f.finish()
    }

    @Test func anUnknownTabIsNotFoundAndNeverReachesTheHandler() async throws {
        let f = try await RemoteFixture(sessions: FakeSessions(browserTabs: [Self.tab: Self.session]))
        let peer = try await peer(f)
        #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
        let ghost = BrowserTabID(host: Self.host, local: "ghost")
        for request in [.browserUpdate(BrowserUpdateParams(tabID: ghost, url: "https://a.test/"))] + ToolScopeRoutingTests.browserTabSamples(ghost).filter({ !Self.isNativeUI($0) }) {
            try await expectRefused(peer, request, code: .notFound)
        }
        #expect(await browserMethods(f).isEmpty)
        await f.finish()
    }

    @Test func withoutAResolverEveryRemoteBrowserRequestIsRefused() async throws {
        let f = try await RemoteFixture()
        let peer = try await peer(f)
        #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
        for request in Self.requests(session: Self.session, tab: Self.tab) {
            try await expectRefused(peer, request, code: .invalidRequest)
        }
        #expect(await browserMethods(f).isEmpty)
        await f.finish()
    }

    @Test func aLocalConnectionNeedsNoTopic() async throws {
        let f = try await RemoteFixture(sessions: FakeSessions(browserTabs: [Self.tab: Self.session]))
        let local = try await f.local()
        for request in Self.requests(session: Self.session, tab: Self.tab) {
            #expect(try await local.request(request) == .accepted, "\(request.method)")
        }
        #expect(await browserMethods(f).count == 15)
        await f.finish()
    }

    /// Unsubscribing drops the admission: the next request is refused again.
    @Test func unsubscribingRevokesTheTopic() async throws {
        let f = try await RemoteFixture(sessions: FakeSessions(browserTabs: [Self.tab: Self.session]))
        let peer = try await peer(f)
        #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
        #expect(try await peer.request(.browserReload(BrowserTabTarget(tabID: Self.tab))) == .accepted)
        #expect(try await peer.request(.unsub(.session(Self.session))) == .accepted)
        for request in Self.remoteRequests(session: Self.session, tab: Self.tab) {
            try await expectRefused(peer, request, code: .notSubscribed)
        }
        #expect(await browserMethods(f) == ["browser.reload"])
        await f.finish()
    }

    /// Fails closed: a request naming no target is refused for every connection kind (unreachable today: every
    /// `browser.*` case names one, `ToolScopeRoutingTests.everyBrowserRequestNamesItsTarget`).
    @Test func aRequestWithoutATargetIsRefusedForEveryKind() async {
        for kind in [ConnectionKind.local, .remote(source: "10.0.0.1")] {
            let refusal = await DaemonServer.browserRefusal(.accountList, sessions: FakeSessions(), kind: kind, topics: [])
            #expect(refusal?.code == .invalidRequest)
        }
    }
}
