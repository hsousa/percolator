import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreBrowserSitesTests {
    nonisolated private static let project = Fixtures.project()
    nonisolated private static let main = Fixtures.session("main", in: project)

    nonisolated private static func request(_ id: String, site: String = "example.com") -> BrowserApprovalRequest {
        BrowserApprovalRequest(id: id, sessionID: main.id, project: "/p", site: site)
    }

    private func connected(seq: UInt64 = 5, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted })
        async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: seq), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private func ids(_ store: DaemonStore) -> [String] { store.pendingBrowserApprovals.map(\.id) }

    @Test func aRequestIsAppendedInArrivalOrder() async {
        let (store, link) = await connected()
        link.emit(6, .browserApprovalRequested(Self.request("b")))
        link.emit(7, .browserApprovalRequested(Self.request("a")))
        await waitUntil { store.pendingBrowserApprovals.count == 2 }
        #expect(ids(store) == ["b", "a"])
        #expect(store.pendingBrowserApprovals[0] == Self.request("b"))
        await store.stop()
    }

    @Test func aDuplicateIDIsIgnored() async {
        let (store, link) = await connected()
        link.emit(6, .browserApprovalRequested(Self.request("a")))
        link.emit(7, .browserApprovalRequested(Self.request("a", site: "other.org")))
        link.emit(8, .browserApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingBrowserApprovals.count == 2 && store.lastSeq == 8 }
        #expect(ids(store) == ["a", "b"])
        #expect(store.pendingBrowserApprovals[0].site == "example.com")
        await store.stop()
    }

    @Test func resolvedRemovesAndAnUnknownIDIsHarmless() async {
        let (store, link) = await connected()
        link.emit(6, .browserApprovalRequested(Self.request("a")))
        link.emit(7, .browserApprovalRequested(Self.request("b")))
        link.emit(8, .browserApprovalResolved("zzz"))
        link.emit(9, .browserApprovalResolved("a"))
        await waitUntil { store.lastSeq == 9 }
        #expect(ids(store) == ["b"])
        await store.stop()
    }

    @Test func aReplayWithTheWelcomeSeqIsApplied() async {
        let (store, link) = await connected(seq: 5)
        link.emit(5, .browserApprovalRequested(Self.request("a")))
        link.emit(5, .browserApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingBrowserApprovals.count == 2 }
        #expect(ids(store) == ["a", "b"])
        #expect(store.lastSeq == 5)
        await store.stop()
    }

    @Test func aReplayedRequestSeenAgainLiveIsNotDuplicated() async {
        let (store, link) = await connected(seq: 5)
        link.emit(5, .browserApprovalRequested(Self.request("a")))
        link.emit(6, .browserApprovalRequested(Self.request("a")))
        link.emit(7, .browserApprovalRequested(Self.request("b")))
        await waitUntil { store.lastSeq == 7 }
        #expect(ids(store) == ["a", "b"])
        await store.stop()
    }

    @Test func aReconnectClearsThenReplays() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 5))
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 9))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.emit(6, .browserApprovalRequested(Self.request("a")))
        first.emit(7, .browserApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingBrowserApprovals.count == 2 }

        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        #expect(store.pendingBrowserApprovals.isEmpty)
        second.emit(9, .browserApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingBrowserApprovals.count == 1 }
        #expect(ids(store) == ["b"])
        await store.stop()
    }

    @Test func answeringRemovesTheRowAtOnceAndSendsTheAnswer() async throws {
        let hold = Hold()
        let link = ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 5),
            beforeAnswering: { if case .browserSitesAnswer = $0 { await hold.arrive() } })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(6, .browserApprovalRequested(Self.request("a")))
        link.emit(7, .browserApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingBrowserApprovals.count == 2 }

        let answer = Task { try await store.answerBrowserApproval("a", .allowOnce) }
        await hold.arrived()
        #expect(ids(store) == ["b"])
        hold.release()
        try await answer.value
        #expect(ids(store) == ["b"])
        #expect(link.intents == [.browserSitesAnswer(BrowserSitesAnswerParams(requestID: "a", answer: .allowOnce))])
        await store.stop()
    }

    @Test func aFailedAnswerRestoresTheRowAtItsOldIndex() async throws {
        let (store, _) = await connected { request in
            if case .browserSitesAnswer = request { .failure(ProtocolError(code: .browserUnavailable, message: "down")) } else { .accepted }
        }
        for id in ["a", "b", "c"] { store.noteBrowserApproval(Self.request(id)) }
        await #expect(throws: ProtocolError.self) { try await store.answerBrowserApproval("b", .deny) }
        #expect(ids(store) == ["a", "b", "c"])
        await store.stop()
    }

    private func failingAnswerLink(seq: UInt64, hold: Hold) -> ScriptedLink {
        ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: seq),
            responder: { request in
                if case .browserSitesAnswer = request { .failure(ProtocolError(code: .browserUnavailable, message: "down")) } else { .accepted }
            },
            beforeAnswering: { if case .browserSitesAnswer = $0 { await hold.arrive() } })
    }

    @Test func aFailureAfterAReconnectDoesNotResurrectTheRow() async throws {
        let hold = Hold()
        let first = failingAnswerLink(seq: 5, hold: hold)
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 9))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.emit(6, .browserApprovalRequested(Self.request("a")))
        await waitUntil { store.pendingBrowserApprovals.count == 1 }

        async let answer: Void = store.answerBrowserApproval("a", .allow)
        await hold.arrived()
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        // The new link's replay no longer holds "a": it timed out or was answered elsewhere.
        second.emit(9, .browserApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingBrowserApprovals.count == 1 }
        hold.release()
        do {
            try await answer
            Issue.record("expected the answer to fail")
        } catch {
            #expect(error is ProtocolError)
        }
        #expect(ids(store) == ["b"])
        await store.stop()
    }

    @Test func aFailureAfterResolvedDoesNotResurrectTheRow() async throws {
        let hold = Hold()
        let link = failingAnswerLink(seq: 5, hold: hold)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(6, .browserApprovalRequested(Self.request("a")))
        link.emit(7, .browserApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingBrowserApprovals.count == 2 }

        async let answer: Void = store.answerBrowserApproval("a", .allow)
        await hold.arrived()
        link.emit(8, .browserApprovalResolved("a"))
        await waitUntil { store.lastSeq == 8 }
        hold.release()
        do {
            try await answer
            Issue.record("expected the answer to fail")
        } catch {
            #expect(error is ProtocolError)
        }
        #expect(ids(store) == ["b"])
        #expect(store.resolvedWhileAnswering.isEmpty && store.answeringApprovals.isEmpty)
        await store.stop()
    }

    @Test func notFoundKeepsTheRowRemoved() async {
        let (store, _) = await connected { request in
            if case .browserSitesAnswer = request { .failure(ProtocolError(code: .notFound, message: "No such approval")) } else { .accepted }
        }
        store.noteBrowserApproval(Self.request("a"))
        store.noteBrowserApproval(Self.request("b"))
        await #expect(throws: ProtocolError.self) { try await store.answerBrowserApproval("a", .allow) }
        #expect(ids(store) == ["b"])
        await store.stop()
    }

    @Test func listRevokeAndClearSendTheRightRequests() async throws {
        let grants = [BrowserSiteGrant(site: "example.com", decision: .allow), BrowserSiteGrant(site: "evil.org", decision: .deny)]
        let (store, link) = await connected { request in
            if case .browserSitesList = request { .browserSiteGrants(BrowserSiteGrantList(grants: grants, persisted: false)) } else { .accepted }
        }
        #expect(try await store.browserSiteGrants(project: "/p") == grants)
        #expect(try await store.browserSiteGrantList(project: "/p") == BrowserSiteGrantList(grants: grants, persisted: false))
        try await store.revokeBrowserSite(project: "/p", site: "example.com")
        try await store.clearBrowserSiteData(project: "/p", site: "evil.org")
        #expect(link.intents == [
            .browserSitesList(BrowserSitesProject(project: "/p")),
            .browserSitesList(BrowserSitesProject(project: "/p")),
            .browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "example.com")),
            .browserSitesClear(BrowserSitesClearParams(project: "/p", site: "evil.org")),
        ])
        await store.stop()
    }

    @Test func aWrongAnswerKindIsUnexpected() async {
        let (store, _) = await connected { _ in .accepted }
        await #expect(throws: ClientError.self) { _ = try await store.browserSiteGrants(project: "/p") }
        await store.stop()
    }
}
